#!/usr/bin/env bash
# scripts/ci/test-gcp-runners.sh -- regression suite for scripts/ci/gcp-runners.sh
# the ephemeral GCP spot runner pool. gcloud and gh are stubs on
# $GCLOUD / $GH; no live call is made. Pins: `up` refuses N above 1, every
# create is SPOT + max-run-duration + DELETE + labelled + impersonated and
# carries its own JIT config in a metadata FILE (never argv), `up` tops the
# pool up, `down` deletes every pool VM and deregisters offline gcp runners.
#
# Usage: bash scripts/ci/test-gcp-runners.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed.
# shellcheck disable=SC2329  # the waitfor predicates are invoked indirectly
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/ci/gcp-runners.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

T="$(mktemp -d -t gcp-runners-test.XXXXXX)" || exit 1
trap 'rm -rf "$T"' EXIT

cat > "$T/gcloud" <<'STUB'
#!/usr/bin/env bash
# Logs one line per call; `instances list` prints $STUB_INSTANCES; a
# --metadata-from-file key=path is dumped so the test can read the files.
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
    *"images describe-from-family"*) [ "${STUB_FAIL:-}" = noimage ] && exit 1 ;;
    *"instances list"*) [ "${STUB_FAIL:-}" = list ] && exit 1; cat "$STUB_INSTANCES" ;;
    *"subnets describe"*) [ "${STUB_FAIL:-}" = subnet ] && exit 1 ;;
    *"instances delete"*) [ "${STUB_FAIL:-}" = delete ] && exit 1 ;;
    *"disks list"*) [ "${STUB_FAIL:-}" = disklist ] && exit 1; cat "${STUB_DISKS:-/dev/null}" ;;
    *"disks delete"*) [ "${STUB_FAIL:-}" = diskdelete ] && exit 1 ;;
    *"instances remove-metadata"*) [ "${STUB_FAIL:-}" = rmmeta ] && exit 1 ;;
    *"instances create"*) [ "${STUB_FAIL:-}" = create ] && { echo "ERROR: (gcloud.compute.instances.create) Could not fetch resource:" >&2; echo " - Quota 'CPUS' exceeded.  Limit: 8.0 in region us-central1." >&2; exit 1; } ;;
    *"instances describe"*)
        d="$4"
        [ "${STUB_GONE:-}" = 1 ] && { echo "ERROR: (gcloud.compute.instances.describe) Could not fetch resource:" >&2; echo " - The resource 'projects/himmel-ci/zones/us-central1-a/instances/$d' was not found" >&2; exit 1; }
        [ "${STUB_GONE:-}" = other ] && { echo "ERROR: (gcloud.compute.instances.describe) Could not fetch resource:" >&2; echo " - The resource 'projects/himmel-ci/zones/us-central1-a/instances/x' was not found" >&2; exit 1; }
        [ "${STUB_GONE:-}" = err ] && { echo "ERROR: (gcloud.compute.instances.describe) HTTPError 503: backend error" >&2; exit 1; } ;;
    *"regions describe"*)
        # the installed gcloud rejects --filter on regions describe (unrecognized arguments)
        case "$*" in *--filter*) echo "ERROR: (gcloud.compute.regions.describe) unrecognized arguments: --filter=quotas.metric=CPUS" >&2; exit 2 ;; esac
        [ "${STUB_FAIL:-}" = quota ] && exit 1
        # --flatten=quotas --format=value(quotas.metric,quotas.limit,quotas.usage): one tab-separated row per quota
        printf 'INSTANCES\t24000.0\t2.0\nCPUS\t%s\nCPUS_ALL_REGIONS\t12.0\t3.0\n' "${STUB_QUOTA:-8.0	1.0}" ;;
esac
exit 0
STUB
cat > "$T/gh" <<'STUB'
#!/usr/bin/env bash
printf 'GH %s\n' "$*" >> "$STUB_LOG"
case "$*" in
    *generate-jitconfig*) [ "${STUB_FAIL:-}" = jit ] && exit 1; echo "JITCFG-abc123" ;;
    *'status=="online"'*) [ "${STUB_ONLINE:-}" = none ] || grep -o 'name=himmel-ci-[^ ]*' "$STUB_LOG" | cut -d= -f2 ;;
    *"actions/runners --jq"*'select(.name=='*)
        rn="$(printf '%s' "$*" | sed -n 's/.*select(\.name=="\([^"]*\)").*/\1/p')"
        [ -n "$rn" ] && grep -qF "name=$rn" "$STUB_LOG" && printf '4242\n' ;;
    *'"\(.id) \(.name)"'*) if [ -n "${STUB_RUNNERS:-}" ]; then cat "$STUB_RUNNERS"; else printf '4242 vm-gone\n'; fi ;;
    *"actions/runners --jq"*) printf '4242\n' ;;
    *"variable get CI_GCP"*) cat "$STUB_VAR" ;;
esac
exit 0
STUB
chmod +x "$T/gcloud" "$T/gh"

mkdir "$T/tmp" && export TMPDIR="$T/tmp"
export GCLOUD="$T/gcloud" GH="$T/gh" STUB_LOG="$T/log" STUB_INSTANCES="$T/instances" STUB_VAR="$T/civar" GCP_RUNNERS_LOCK="$T/lock"
run() { : > "$STUB_LOG"; bash "$SUT" "$@" > "$T/out" 2>&1; echo $?; }
creates() { grep -c 'instances create' "$STUB_LOG"; }

: > "$STUB_INSTANCES"
for n in 2 3 5 0 abc; do
    rc="$(run up "$n")"
    if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "up $n is refused"; else bad "up $n: rc=$rc creates=$(creates)"; fi
done

cap="$(sed -n 's/^MAX_N=\([0-9]*\).*/\1/p' "$SUT")"
vcpus="$(sed -n 's/^MACHINE=.*:-e2-standard-\([0-9]*\)}".*/\1/p' "$SUT")"
if [ -n "$cap" ] && [ -n "$vcpus" ] && [ $((1 + cap * vcpus)) -le 8 ] && [ $((1 + (cap + 1) * vcpus)) -gt 8 ]; then ok "MAX_N=$cap x $vcpus vCPU plus the 1-vCPU proxy fits the 8-vCPU pin, one more VM does not"; else bad "quota arithmetic: cap='$cap' vcpus='$vcpus'"; fi
printf 'himmel-ci-existing-1\n' > "$STUB_INSTANCES"
rc="$(run up 2)"
if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ] && ! grep -q 'generate-jitconfig' "$STUB_LOG"; then ok "a 2nd runner is refused before any JIT request or create"; else bad "2nd runner: rc=$rc creates=$(creates)"; fi
: > "$STUB_INSTANCES"

rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "up 1 creates 1"; else bad "up 1: rc=$rc creates=$(creates)"; fi
rc="$(run up)";   if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "up defaults to 1"; else bad "up default: rc=$rc creates=$(creates)"; fi
unset GCP_RUNNERS_IMAGE_FAMILY GCP_RUNNERS_IMAGE_PROJECT
rc="$(run up)"
if [ "$rc" -eq 0 ] && grep -qF -- '--image-family=himmel-ci-runner --image-project=himmel-ci ' < <(grep 'instances create' "$STUB_LOG"); then ok "a default up boots the baked himmel-ci-runner image of the pool project"; else bad "default image: rc=$rc $(grep -o -- '--image-[a-z]*=[^ ]*' "$STUB_LOG" | tr '\n' ' ')"; fi
if grep -qF 'compute images describe-from-family himmel-ci-runner --project=himmel-ci ' "$STUB_LOG"; then ok "a default up probes the himmel-ci-runner family of the pool project"; else bad "no image family probe"; fi
export STUB_FAIL=noimage
rc="$(run up)"
if [ "$rc" -eq 0 ] && grep -qF -- '--image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud ' < <(grep 'instances create' "$STUB_LOG") && grep -q 'gcp-image.sh bake' "$T/out"; then ok "with no baked image, up warns and boots stock ubuntu"; else bad "fallback: rc=$rc $(grep -o -- '--image-[a-z]*=[^ ]*' "$STUB_LOG" | tr '\n' ' ')"; fi
for o in 'FAMILY my-fam my-fam himmel-ci' 'PROJECT my-proj himmel-ci-runner my-proj'; do
    read -r key val fam proj <<< "$o"
    rc="$(export "GCP_RUNNERS_IMAGE_${key}=$val"; run up)"
    if [ "$rc" -eq 0 ] && grep -qF -- "--image-family=$fam --image-project=$proj " < <(grep 'instances create' "$STUB_LOG") && ! grep -q 'describe-from-family' "$STUB_LOG"; then ok "an explicit GCP_RUNNERS_IMAGE_$key is honored with no probe or fallback"; else bad "override $key: rc=$rc $(grep -o -- '--image-[a-z]*=[^ ]*' "$STUB_LOG" | tr '\n' ' ')"; fi
done
unset STUB_FAIL

rc="$(run up 1)"
for f in '--provisioning-model=SPOT' '--max-run-duration=75m' '--instance-termination-action=DELETE' \
         '--labels=himmel-ci-runner=gcp' '--impersonate-service-account=himmel-ci-runner@himmel-ci.iam.gserviceaccount.com' \
         '--machine-type=e2-standard-4' '--boot-disk-type=pd-balanced' '--boot-disk-size=50GB' '--project=himmel-ci' '--no-service-account' '--no-scopes' '--network=himmel-ci-net' '--subnet=himmel-ci-net' '--no-address' '--zone=us-central1-a'; do
    n="$(grep 'instances create' "$STUB_LOG" | grep -cF -- "$f")"
    if [ "$n" -eq 1 ]; then ok "the create carries $f"; else bad "creates carrying $f: $n of 1"; fi
done
total="$(grep -c '^GCLOUD ' "$STUB_LOG")"
imp="$(grep '^GCLOUD ' "$STUB_LOG" | grep -c -- '--impersonate-service-account=himmel-ci-runner@himmel-ci.iam.gserviceaccount.com')"
if [ "$total" -gt 0 ] && [ "$total" -eq "$imp" ]; then ok "all $total gcloud calls impersonate the runner SA"; else bad "impersonated $imp of $total gcloud calls"; fi

if grep -q 'JITCFG-abc123' < <(grep '^GCLOUD ' "$STUB_LOG"); then bad "JIT config leaked into a gcloud argv"; else ok "JIT config is not in any gcloud argv"; fi
if grep -q '^FILE jit-config <<' "$STUB_LOG" && grep -q 'JITCFG-abc123' "$STUB_LOG"; then ok "JIT config is passed as a metadata file"; else bad "JIT config metadata file missing"; fi
if ! grep -q 'registration-token' "$STUB_LOG"; then ok "no shared registration token is requested"; else bad "registration token still requested"; fi
n="$(grep -c 'generate-jitconfig' "$STUB_LOG")"; if [ "$n" -eq 1 ]; then ok "one JIT config per VM"; else bad "JIT configs requested: $n of 1"; fi
if grep -qF 'labels[]=gcp' < <(grep 'generate-jitconfig' "$STUB_LOG") && grep -qF 'labels[]=self-hosted' < <(grep 'generate-jitconfig' "$STUB_LOG") && grep -q 'name=himmel-ci-' < <(grep 'generate-jitconfig' "$STUB_LOG"); then ok "JIT config carries the self-hosted and gcp labels and a unique name"; else bad "JIT config lacks labels / name"; fi
# shellcheck disable=SC2016  # the literal startup-script line, not an expansion
if grep -q '^FILE startup-script <<' "$STUB_LOG" && grep -q '^export ACTIONS_RUNNER_INPUT_JITCONFIG="$jit"' "$STUB_LOG" && ! grep -q -- '--jitconfig' "$STUB_LOG"; then ok "startup script hands the JIT config to run.sh through the environment, never argv"; else bad "startup script passes the JIT config on argv or not at all"; fi

if grep -q '^FILE proxy-env <<' "$STUB_LOG" && grep -q '^HTTPS_PROXY=http://[0-9.]*:3128$' "$STUB_LOG" && grep -q '^NO_PROXY=169.254.169.254' "$STUB_LOG"; then ok "proxy env is passed as the proxy-env metadata file"; else bad "proxy-env metadata file missing"; fi
if grep -q 'md proxy-env' "$STUB_LOG" && grep -q 'apt.conf.d/95ci-proxy' "$STUB_LOG"; then ok "startup script wires the proxy into apt"; else bad "startup script does not wire the proxy"; fi
if ! grep -q '> /opt/runner/\.env' "$STUB_LOG" && grep -q '^rm -f /opt/runner/.env$' "$STUB_LOG"; then ok "no runner-writable .env carries the hook or repo"; else bad "startup script still writes /opt/runner/.env"; fi
pe="$(grep -n 'md proxy-env' "$STUB_LOG" | head -1 | cut -d: -f1)"; au="$(grep -n 'apt-get update' "$STUB_LOG" | head -1 | cut -d: -f1)"
if [ -n "$pe" ] && [ -n "$au" ] && [ "$pe" -lt "$au" ]; then ok "the proxy is set before the first apt call"; else bad "proxy set after apt (pe=$pe au=$au)"; fi

n="$(grep 'instances remove-metadata' "$STUB_LOG" | grep -c -- '--keys=jit-config')"
if [ "$n" -eq 1 ]; then ok "jit-config is removed from each VM's metadata"; else bad "remove-metadata calls: $n of 1"; fi
last_create="$(grep -n 'instances create' "$STUB_LOG" | tail -1 | cut -d: -f1)"; first_rm="$(grep -n 'instances remove-metadata' "$STUB_LOG" | head -1 | cut -d: -f1)"
if [ -n "$last_create" ] && [ -n "$first_rm" ] && [ "$first_rm" -gt "$last_create" ]; then ok "jit-config is removed only after the VMs are created"; else bad "remove-metadata order: create=$last_create rm=$first_rm"; fi
if grep -q 'iptables -A OUTPUT -d 169.254.169.254 -m owner --uid-owner runner -j REJECT' "$STUB_LOG"; then ok "startup script rejects metadata-server traffic from the runner uid"; else bad "no iptables owner-match REJECT"; fi
if grep -q '^FILE job-started-hook <<' "$STUB_LOG" && grep -q 'fork guard' "$STUB_LOG" && grep -q '^chown root:root /usr/local/lib/himmel/job-started-hook.sh' "$STUB_LOG"; then ok "fork guard hook is installed root-owned"; else bad "fork guard hook not installed root-owned"; fi
# shellcheck disable=SC2016  # the literal startup-script text, not an expansion
if grep -q '^runuser -u runner -- env XDG_RUNTIME_DIR="/run/user/${runner_uid}"' "$STUB_LOG" && grep -q 'ACTIONS_RUNNER_HOOK_JOB_STARTED=/usr/local/lib/himmel/job-started-hook.sh HIMMEL_CI_RUNNER_REPO="$repo"' "$STUB_LOG" && grep -q '^loginctl enable-linger runner' "$STUB_LOG"; then ok "run.sh starts via runuser with XDG_RUNTIME_DIR, the root-owned hook and the pool repo, runner lingering"; else bad "runuser launch line wrong"; fi
ru_lines="$(grep '^runuser' "$STUB_LOG")"
if grep -q 'ACTIONS_RUNNER_INPUT_JITCONFIG' "$STUB_LOG" && ! grep -q 'JITCONFIG' <<< "$ru_lines"; then ok "the JIT config is not on the runuser argv"; else bad "the JIT config reaches argv"; fi
if [ ! -r "$ROOT/scripts/vm/ci-runner/job-started-hook.sh" ] || [ ! -r "$ROOT/scripts/ci/gcp-runner-startup.sh" ]; then bad "the hook or startup script is unreadable"; elif grep -qF 'yotamleo/Himmel' "$ROOT/scripts/vm/ci-runner/job-started-hook.sh" "$ROOT/scripts/ci/gcp-runner-startup.sh"; then bad "a stale yotamleo/Himmel slug is baked into the runner scripts"; else ok "no stale yotamleo/Himmel slug in the hook or startup script"; fi
if grep -q '^md job-started-hook > /usr/local/lib/himmel/job-started-hook.sh || exit 1$' "$STUB_LOG" && grep -q '^\[ -s /usr/local/lib/himmel/job-started-hook.sh \] || exit 1$' "$STUB_LOG"; then ok "startup script fails closed on a missing or empty fork guard hook"; else bad "fork guard hook write is not checked"; fi
if grep -q 'poweroff' "$STUB_LOG"; then ok "startup script powers the VM off after the one job"; else bad "startup script never powers off"; fi
bun_want="$(tr -d '[:space:]' < "$ROOT/.bun-version")"
if grep -q "^BUN_VERSION=$bun_want\$" "$STUB_LOG" && grep -q '^BUN_SHA256=[0-9a-f]\{64\}$' "$STUB_LOG" && grep -q 'sha256sum -c' "$STUB_LOG" && grep -q 'install -D -m 755 -o runner -g runner .* /home/runner/.bun/bin/bun' "$STUB_LOG"; then ok "startup script bakes the pinned bun (sha256-checked) at the path setup-bun expects"; else bad "bun is not baked into the runner image"; fi
if grep -q '^python3 -m pip install --break-system-packages --ignore-installed .*pre-commit==' "$STUB_LOG"; then ok "pre-commit pip install ignores the apt-owned packaging (no uninstall)"; else bad "pip install can try to uninstall a debian package"; fi

if [ -z "$(ls -A "$TMPDIR")" ]; then ok "up leaves no JIT config on disk"; else bad "up left files in TMPDIR: $(ls "$TMPDIR")"; fi

export STUB_ONLINE=none GCP_RUNNERS_ONLINE_WAIT=1 GCP_RUNNERS_ONLINE_POLL=1
: > "$STUB_INSTANCES"
rc="$(run up 1)"
n="$(grep 'instances remove-metadata' "$STUB_LOG" | grep -c -- '--keys=jit-config')"
if [ "$rc" -eq 0 ] && [ "$n" -eq 1 ]; then ok "jit-config is removed even when the runner never comes online"; else bad "never-online: rc=$rc removals=$n"; fi
unset STUB_ONLINE GCP_RUNNERS_ONLINE_WAIT GCP_RUNNERS_ONLINE_POLL

: > "$STUB_INSTANCES"
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "up 1 with an empty pool creates 1"; else bad "top-up: rc=$rc creates=$(creates)"; fi
printf 'a\n' > "$STUB_INSTANCES"
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 0 ]; then ok "up 1 with 1 live VM creates 0"; else bad "full pool: rc=$rc creates=$(creates)"; fi

printf 'vm-a\nvm-b\n' > "$STUB_INSTANCES"
rc="$(run down)"
if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 0 ]; then ok "down exits 0 and creates nothing"; else bad "down: rc=$rc creates=$(creates)"; fi
if grep -q 'vm-a' < <(grep 'instances delete' "$STUB_LOG") && grep -q 'vm-b' < <(grep 'instances delete' "$STUB_LOG"); then ok "down deletes every pool VM"; else bad "down did not delete vm-a and vm-b"; fi
if grep -q 'GH api -X DELETE repos/yotamleo-org/Himmel/actions/runners/4242' "$STUB_LOG"; then ok "down deregisters the offline gcp runner"; else bad "down did not deregister the offline runner"; fi

export STUB_FAIL=list
rc="$(run up 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "up refuses to create when pool discovery fails"; else bad "discovery failure: rc=$rc creates=$(creates)"; fi
export STUB_FAIL=delete
printf 'vm-a\n' > "$STUB_INSTANCES"
rc="$(run down)"; if [ "$rc" -ne 0 ] && ! grep -q 'pool deleted' "$T/out"; then ok "down fails when a delete fails"; else bad "down after failed delete: rc=$rc"; fi
unset STUB_FAIL

printf 'a\n' > "$STUB_INSTANCES"; echo on > "$STUB_VAR"; : > "$STUB_LOG"
bash "$SUT" watch 1 --interval 1 > "$T/watch.out" 2>&1 &
wpid=$!
waitfor() { local _; for _ in $(seq 1 100); do "$@" && return 0; sleep 0.1; done; return 1; }
# shellcheck disable=SC2317  # invoked indirectly through waitfor
listed() { grep -q "instances list" "$STUB_LOG"; }
# shellcheck disable=SC2317
topped() { [ "$(creates)" -ge 1 ]; }
# shellcheck disable=SC2317
stopped() { ! kill -0 "$wpid" 2>/dev/null; }
if waitfor listed && [ "$(creates)" -eq 0 ]; then ok "watch creates nothing while the pool is full"; else bad "watch first pass: creates=$(creates)"; fi
: > "$STUB_INSTANCES"
if waitfor topped; then ok "watch tops the pool up after a VM disappears"; else bad "watch never topped up"; fi
printf 'a\n' > "$STUB_INSTANCES"
echo off > "$STUB_VAR"
if waitfor stopped; then ok "watch exits once CI_GCP is off"; else bad "watch still running after CI_GCP off"; kill "$wpid" 2>/dev/null; fi
if grep -q 'instances delete' "$STUB_LOG" && grep -q 'pool deleted' "$T/watch.out"; then ok "watch runs down on exit"; else bad "watch did not run down"; fi
for n in 2 5; do
    rc="$(run watch "$n")"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "watch $n is refused"; else bad "watch $n: rc=$rc"; fi
done

: > "$STUB_INSTANCES"
if [ "$(uname -s)" = Linux ]; then
    rm -f "$T/held"; ( flock 9; : > "$T/held"; sleep 5 ) 9> "$GCP_RUNNERS_LOCK" &
    holder=$!
    for _ in $(seq 1 300); do [ -e "$T/held" ] && break; sleep 0.1; done
    rc="$(run up 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "up refuses while another up holds the lock"; else bad "locked up: rc=$rc creates=$(creates)"; fi
    wait "$holder"
    rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "up proceeds once the lock is free"; else bad "unlocked up: rc=$rc creates=$(creates)"; fi
else
    ok "flock lock cases skipped: not Linux"
fi

: > "$STUB_INSTANCES"
rc="$(GCP_RUNNERS_UNAME=Darwin run up 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ] && grep -q 'Linux' "$T/out"; then ok "up refuses off Linux"; else bad "non-Linux up: rc=$rc creates=$(creates)"; fi

export STUB_FAIL=create
rc="$(run up 1)"
n="$(grep 'instances remove-metadata' "$STUB_LOG" | grep -c -- '--keys=jit-config')"
if [ "$rc" -ne 0 ] && [ "$n" -eq 1 ]; then ok "a failed create drops jit-config from the VM attempted"; else bad "create fail: rc=$rc removals=$n of 1"; fi
if grep -q 'gcp-image.sh bake' "$T/out"; then ok "a failed create names the image and how to bake it"; else bad "create failure gives no bake hint"; fi
export STUB_FAIL=jit
rc="$(run up 1)"
n="$(grep 'instances remove-metadata' "$STUB_LOG" | grep -c -- '--keys=jit-config')"
if [ "$rc" -ne 0 ] && [ "$n" -eq 0 ] && [ "$(creates)" -eq 0 ]; then ok "a failed JIT request creates no VM and removes nothing"; else bad "jit fail: rc=$rc removals=$n creates=$(creates)"; fi
unset STUB_FAIL

export STUB_FAIL=create STUB_GONE=1
rc="$(run up 1)"
if [ "$rc" -ne 0 ] && ! grep -q 'instances remove-metadata' "$STUB_LOG" && ! grep -q 'instances delete' "$STUB_LOG" && grep -q 'instances create failed for himmel-ci-' "$T/out"; then ok "a create that left no instance makes no remove-metadata or delete call"; else bad "gone create: rc=$rc"; fi
if grep -q 'GH api -X DELETE repos/yotamleo-org/Himmel/actions/runners/4242' "$STUB_LOG"; then ok "the runner minted for a failed create is deleted"; else bad "orphan runner not deleted"; fi
unset STUB_FAIL STUB_GONE

export STUB_FAIL=create STUB_GONE=err
rc="$(run up 1)"
if [ "$rc" -ne 0 ] && grep -q 'instances remove-metadata' "$STUB_LOG" && ! grep -q 'GH api -X DELETE' "$STUB_LOG"; then ok "an uncertain describe keeps the jit-config cleanup and the runner"; else bad "uncertain describe: rc=$rc"; fi
unset STUB_FAIL STUB_GONE
export STUB_FAIL=create STUB_GONE=other
rc="$(run up 1)"
if [ "$rc" -ne 0 ] && grep -q 'instances remove-metadata' "$STUB_LOG" && ! grep -q 'GH api -X DELETE' "$STUB_LOG"; then ok "a not-found for a different resource is treated as uncertain"; else bad "other not-found: rc=$rc"; fi
unset STUB_FAIL STUB_GONE

for q in ".	1.0" "8.0	1..0"; do
    export STUB_QUOTA="$q"
    rc="$(run up 1)"
    if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "malformed quota '$q' refuses to create"; else bad "malformed quota '$q': rc=$rc creates=$(creates)"; fi
done
unset STUB_QUOTA

: > "$STUB_INSTANCES"
for q in "8.0	7.0" "8.0	5.0" "16.0	6.0"; do
    export STUB_QUOTA="$q"
    rc="$(run up 1)"
    if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ] && ! grep -q 'generate-jitconfig' "$STUB_LOG" && grep -q 'CPUS' "$T/out"; then ok "quota '$q' leaves no headroom for 4 vCPU: nothing minted or created"; else bad "quota '$q': rc=$rc creates=$(creates)"; fi
done
export STUB_QUOTA="8.0	4.0"
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "quota with exactly 4 vCPU headroom creates the VM"; else bad "exact headroom: rc=$rc"; fi
export STUB_QUOTA="8.0	4.0" GCP_RUNNERS_MACHINE=e2-custom-4-8192
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "a custom machine type counts its vCPU field, not the memory"; else bad "custom machine: rc=$rc"; fi
export STUB_QUOTA="8.0	4.0" GCP_RUNNERS_MACHINE=n2-custom-4-32768-ext
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "an extended-memory custom type (-ext suffix) counts its vCPU field"; else bad "custom -ext machine: rc=$rc"; fi
export STUB_QUOTA="8.0	0.0" GCP_RUNNERS_MACHINE=n2-custom-08-32768-ext
rc="$(run up 1)"; if [ "$rc" -eq 0 ] && [ "$(creates)" -eq 1 ]; then ok "a zero-padded vCPU field is read as decimal, not octal"; else bad "custom 08 machine: rc=$rc"; fi
unset STUB_QUOTA GCP_RUNNERS_MACHINE
export STUB_FAIL=quota
rc="$(run up 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "an unreadable quota refuses to create"; else bad "quota read fail: rc=$rc"; fi
unset STUB_FAIL

export STUB_FAIL=rmmeta
rc="$(run up 1)"
if [ "$rc" -ne 0 ] && grep -q 'instances delete himmel-ci-' "$STUB_LOG" && ! grep -q 'created 1 VM' "$T/out"; then ok "an undroppable jit-config deletes the VM and fails up"; else bad "rmmeta fail: rc=$rc"; fi
unset STUB_FAIL

# shellcheck disable=SC2016  # the literal script text, not an expansion
if grep -qF 'pending=(${left[@]+"${left[@]}"})' "$SUT" && ! grep -qF 'pending=("${left[@]}")' "$SUT"; then ok "drop_jit guards the empty left[] expansion"; else bad "drop_jit expands left[] unguarded"; fi

SS="$ROOT/scripts/ci/gcp-runner-startup.sh"
if grep -q '^chown root:root /usr/local/lib/himmel/job-started-hook.sh || exit 1$' "$SS" && grep -q '^chmod 755 /usr/local/lib/himmel/job-started-hook.sh || exit 1$' "$SS"; then ok "fork guard hook chown/chmod fail closed"; else bad "hook chown/chmod can fail silently"; fi
if grep -q '^systemctl enable --now atd' "$SS" && ! grep -q '|| true' < <(grep '^systemctl enable --now atd' "$SS") && grep -q '^systemctl is-active --quiet atd || exit 1$' "$SS"; then ok "a failed atd start fails the startup"; else bad "atd start failure is swallowed"; fi
fixture='- actions-runner-linux-x64-2.339.1.tar.gz <!-- BEGIN SHA linux-x64 -->54f810059f43463d2caf9d57fec2fc04fab8f57fd207c6d77be57ff7f07ba11f<!-- END SHA linux-x64 -->'
fix_sha="$(sed -n 's/.*BEGIN SHA linux-x64 -->\([0-9a-f]\{64\}\)<!--.*/\1/p' <<< "$fixture")"
pin_ver="$(sed -n 's/^RUNNER_VERSION=\([0-9.]*\)$/\1/p' "$SS")"; pin_sha="$(sed -n 's/^RUNNER_SHA256=\([0-9a-f]\{64\}\)$/\1/p' "$SS")"
if [ "$pin_ver" = 2.339.1 ] && [ -n "$pin_sha" ] && [ "$pin_sha" = "$fix_sha" ]; then ok "startup script pins the runner version and the release's sha256"; else bad "runner pin: ver='$pin_ver' sha='$pin_sha'"; fi
if ! grep -q 'releases/latest' "$SS"; then ok "startup script no longer resolves the latest runner release"; else bad "startup script still resolves releases/latest"; fi
ck="$(grep -n 'sha256sum -c' "$SS" | head -1 | cut -d: -f1)"; tx="$(grep -n 'tar -xz' "$SS" | head -1 | cut -d: -f1)"
if [ -n "$ck" ] && [ -n "$tx" ] && [ "$ck" -lt "$tx" ] && grep -q '|| exit 1$' < <(grep 'sha256sum -c' "$SS"); then ok "the tarball checksum is verified, fail closed, before extract"; else bad "checksum check missing or after extract (ck=$ck tx=$tx)"; fi

export STUB_FAIL=subnet
: > "$STUB_INSTANCES"
rc="$(run up 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ] && grep -q 'gcp-net.sh' "$T/out"; then ok "up refuses without the dedicated subnet"; else bad "no-subnet up: rc=$rc creates=$(creates)"; fi
rc="$(run watch 1 --interval 1)"; if [ "$rc" -ne 0 ] && [ "$(creates)" -eq 0 ]; then ok "watch refuses without the dedicated subnet"; else bad "no-subnet watch: rc=$rc"; fi
unset STUB_FAIL

# shellcheck disable=SC2016  # the literal source text, not an expansion
slug="$(sed -n 's/^REPO="\${GCP_RUNNERS_REPO:-\([^}]*\)}".*$/\1/p' "$SUT")"
if [ "$slug" = yotamleo-org/Himmel ]; then ok "the default repo slug is yotamleo-org/Himmel"; else bad "stale default slug '$slug'"; fi

iso() { python3 -c 'import sys,datetime; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).isoformat())' "$1"; }
NOW=1797000000
export GCP_RUNNERS_NOW=$NOW STUB_DISKS="$T/disks"
fresh="$(iso $((NOW - 10 * 60)))"; stale="$(iso $((NOW - 90 * 60)))"
printf 'vm-fresh RUNNING us-central1-a %s\nvm-old RUNNING us-central1-a %s\nvm-dead TERMINATED us-central1-a %s\nvm-stop STOPPED us-central1-a %s\n' "$fresh" "$stale" "$fresh" "$fresh" > "$STUB_INSTANCES"
printf 'himmel-ci-orphan us-central1-a\n' > "$STUB_DISKS"
rc="$(run reap)"
if [ "$rc" -eq 0 ] && grep -q 'instances delete vm-old ' "$STUB_LOG" && grep -q 'instances delete vm-dead ' "$STUB_LOG" && grep -q 'instances delete vm-stop ' "$STUB_LOG"; then ok "reap deletes the aged, TERMINATED and STOPPED pool VMs"; else bad "reap deletes: rc=$rc"; fi
if ! grep -q 'instances delete vm-fresh ' "$STUB_LOG"; then ok "reap keeps a fresh RUNNING VM"; else bad "reap deleted the fresh VM"; fi
if grep -q 'disks delete himmel-ci-orphan --zone=us-central1-a' "$STUB_LOG"; then ok "reap deletes an unattached himmel-ci disk"; else bad "reap left the orphan disk"; fi
if grep -q 'GH api -X DELETE repos/yotamleo-org/Himmel/actions/runners/4242' "$STUB_LOG"; then ok "reap deregisters the offline gcp runner"; else bad "reap kept the offline runner"; fi
if grep -v -q -- '--impersonate-service-account=himmel-ci-runner@' < <(grep '^GCLOUD ' "$STUB_LOG"); then bad "a reap gcloud call did not impersonate the runner SA"; else ok "every reap gcloud call impersonates the runner SA"; fi
printf '5001 vm-fresh\n5002 vm-gone\n' > "$T/runners"
export STUB_RUNNERS="$T/runners"; rc="$(run reap)"; unset STUB_RUNNERS
if [ "$rc" -eq 0 ] && ! grep -q 'runners/5001' "$STUB_LOG" && grep -q 'DELETE repos/yotamleo-org/Himmel/actions/runners/5002' "$STUB_LOG"; then ok "reap keeps an offline gcp runner whose VM is still booting, deregisters one with no live VM"; else bad "reap runner/VM matching: rc=$rc"; fi
rc="$(run reap --max-age-min 120)"
if [ "$rc" -eq 0 ] && ! grep -q 'instances delete vm-old ' "$STUB_LOG" && grep -q 'instances delete vm-dead ' "$STUB_LOG"; then ok "reap --max-age-min moves the age threshold, dead VMs still go"; else bad "reap --max-age-min 120: rc=$rc"; fi
rc="$(run reap --max-age-min 0120)"
if [ "$rc" -eq 0 ] && ! grep -q 'instances delete vm-old ' "$STUB_LOG"; then ok "reap --max-age-min with a leading zero is decimal, not octal"; else bad "reap --max-age-min 0120: rc=$rc"; fi
rc="$(run reap --dry-run)"
if [ "$rc" -eq 0 ] && ! grep -q 'instances delete\|disks delete\|DELETE' "$STUB_LOG" && grep -q 'DRY-RUN .*instances delete vm-old' "$T/out" && grep -q 'DRY-RUN .*disks delete himmel-ci-orphan' "$T/out" && grep -q 'DRY-RUN .*runners/4242' "$T/out"; then ok "reap --dry-run prints every delete and runs none"; else bad "reap --dry-run: rc=$rc"; fi
printf 'vm-fresh RUNNING us-central1-a %s\n' "$fresh" > "$STUB_INSTANCES"; : > "$STUB_DISKS"
rc="$(run reap)"
if [ "$rc" -eq 0 ] && ! grep -q 'instances delete\|disks delete' "$STUB_LOG"; then ok "reap with a clean pool deletes no VM or disk"; else bad "clean reap: rc=$rc"; fi
printf 'vm-dead TERMINATED us-central1-a %s\n' "$fresh" > "$STUB_INSTANCES"
export STUB_FAIL=delete; rc="$(run reap)"; unset STUB_FAIL
if [ "$rc" -ne 0 ] && ! grep -q 'reap done' "$T/out"; then ok "reap fails when a VM delete fails"; else bad "reap hid a failed delete: rc=$rc"; fi
export STUB_FAIL=list; rc="$(run reap)"; unset STUB_FAIL
if [ "$rc" -ne 0 ]; then ok "reap refuses when pool discovery fails"; else bad "reap ignored a failed discovery"; fi
for a in "--max-age-min" "--max-age-min abc" "--max-age-min 0" "--max-age-min 75" "--bogus"; do
    # shellcheck disable=SC2086  # the case words are the arguments
    rc="$(run reap $a)"; if [ "$rc" -eq 2 ]; then ok "reap $a is a usage error"; else bad "reap $a: rc=$rc"; fi
done
printf 'vm-weird RUNNING us-central1-a not-a-time\n' > "$STUB_INSTANCES"
rc="$(run reap)"
if [ "$rc" -eq 0 ] && ! grep -q 'instances delete vm-weird ' "$STUB_LOG" && grep -q 'keeping it' "$T/out"; then ok "reap keeps a VM with an unreadable creationTimestamp"; else bad "reap deleted or choked on an unreadable timestamp: rc=$rc"; fi
if [ "$(uname -s)" = Linux ]; then
    printf 'vm-old RUNNING us-central1-a %s\n' "$stale" > "$STUB_INSTANCES"
    rm -f "$T/held"; ( flock 9; : > "$T/held"; sleep 5 ) 9> "$GCP_RUNNERS_LOCK" &
    holder=$!
    for _ in $(seq 1 300); do [ -e "$T/held" ] && break; sleep 0.1; done
    rc="$(run reap)"
    if [ "$rc" -ne 0 ] && ! grep -q 'instances delete' "$STUB_LOG"; then ok "reap refuses to race an up holding the pool lock"; else bad "locked reap: rc=$rc"; fi
    rc="$(run reap --dry-run)"
    if [ "$rc" -eq 0 ] && grep -q 'DRY-RUN .*instances delete vm-old' "$T/out"; then ok "reap --dry-run takes no lock"; else bad "dry-run reap blocked by the lock: rc=$rc"; fi
    wait "$holder"
    rc="$(run reap)"
    if [ "$rc" -eq 0 ] && grep -q 'instances delete vm-old ' "$STUB_LOG"; then ok "reap proceeds once the lock is free"; else bad "unlocked reap: rc=$rc"; fi
fi
unset GCP_RUNNERS_NOW
# shellcheck disable=SC2016  # the literal LOCKFILE line, not an expansion
if grep -q '^LOCKFILE="${GCP_RUNNERS_LOCK:-${HIMMEL_STATE_DIR:-$HOME/.himmel/state}/gcp-runners.lock}"$' "$SUT" && ! grep -q '^LOCKFILE=.*[/]tmp' "$SUT"; then ok "the pool lock defaults to the himmel state dir, not the shared tmpfs"; else bad "the pool lock is not under the state dir"; fi

rc="$(run frobnicate)"; if [ "$rc" -ne 0 ]; then ok "unknown subcommand is refused"; else bad "unknown subcommand accepted"; fi

if [ "$fails" -eq 0 ]; then echo "PASS: $0"; exit 0; fi
echo "FAILED: $fails case(s)" >&2
exit 1

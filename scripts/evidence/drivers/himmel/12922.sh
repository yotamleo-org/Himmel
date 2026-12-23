#!/usr/bin/env bash
# evidence: gcp-worker.sh refuses a raw credential in an argument, an environment variable or injected metadata, and its dry-run manifest binds secretAccessor on the one named secret to a dedicated service account, with a restart-safe systemd unit and no key literal in the output.
# verify: feature
# mutate: scripts/station-ops/gcp-worker.sh::|| die "refusing: $n is set in the environment
# not-shown: a live GCP project, a real VM boot, Tailscale enrolment and the in-VM fetch (https://cloud.google.com/secret-manager/docs), all of which need the operator's credits and login
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
sut="$tree/scripts/station-ops/gcp-worker.sh"
if [ ! -f "$sut" ]; then
    echo "1. scripts/station-ops/gcp-worker.sh is absent at this ref"
    fail "no gcp-worker.sh"
fi
work="$(mktemp -d "${TMPDIR:?}/ev-12922.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
printf '#!/bin/sh\necho called >> "%s/gcloud-called"\n' "$work" > "$work/gcloud"
chmod +x "$work/gcloud"
key="sk-or-""v1-$(printf '%040d' 7)"

w() { env -i PATH="$PATH" HOME="$work" TMPDIR="$work" GCLOUD="$work/gcloud" bash "$sut" --dry-run --project demo-proj-123 "$@" up 2>&1; }

bad=""
echo '$ gcp-worker.sh --dry-run up --repo-ref <key>'
o1="$(w --repo-ref "$key")"; r1=$?
echo "exit $r1: $(head -n 1 <<< "$o1")"
envvar="ANTHROPIC_""API_KEY"
echo "\$ gcp-worker.sh --dry-run up   (with $envvar set in the environment)"
o2="$(env -i PATH="$PATH" HOME="$work" TMPDIR="$work" GCLOUD="$work/gcloud" "$envvar=placeholder" bash "$sut" --dry-run --project demo-proj-123 up 2>&1)"; r2=$?
echo "exit $r2: $(head -n 1 <<< "$o2")"
echo '$ gcp-worker.sh --dry-run up --metadata api=harmless'
o3="$(w --metadata api=harmless)"; r3=$?
echo "exit $r3: $(head -n 1 <<< "$o3")"
[ "$r1" = 2 ] || bad="$bad arg-key-not-refused"
[ "$r2" = 2 ] || bad="$bad env-key-not-refused"
[ "$r3" = 2 ] || bad="$bad metadata-not-refused"
[ ! -e "$work/gcloud-called" ] || bad="$bad gcloud-reached"

echo '$ gcp-worker.sh --dry-run --project demo-proj-123 up'
man="$(w)"; r4=$?
echo "$man" | grep -E '^\+ gcloud (secrets add-iam|iam service-accounts create|compute instances create)' | sed -E 's/[A-Za-z0-9._-]+@[A-Za-z0-9._-]+/<service-account>/g' | cut -c1-210
[ "$r4" = 0 ] || bad="$bad dry-run-rc=$r4"
n_bind="$(grep -c 'add-iam-policy-binding' <<< "$man")"
grep -q '^+ gcloud secrets add-iam-policy-binding himmel-openrouter-key .*--role=roles/secretmanager.secretAccessor' <<< "$man" || bad="$bad no-secret-binding"
[ "$n_bind" = 1 ] || bad="$bad bindings=$n_bind"
! grep -q 'projects add-iam-policy-binding' <<< "$man" || bad="$bad project-wide-binding"
at='@'
want_sa="hw-himmel-proofing-worker${at}demo-proj-123.iam.gserviceaccount.com"
grep -qF -- "--service-account=$want_sa" <<< "$man" || bad="$bad vm-not-worker-sa"
member="$(grep -oE -- '--member=serviceAccount:[^ ]+' <<< "$man" | head -n 1)"
vm_sa="$(grep -oE -- '--service-account=[^ ]+' <<< "$man" | head -n 1)"
[ -n "$member" ] && [ "${member#--member=serviceAccount:}" = "${vm_sa#--service-account=}" ] || bad="$bad binding-member-is-not-the-vm-account"
meta="$(grep -oE -- '--metadata[a-z-]*=' <<< "$man" | wc -l)"
{ [ "$meta" = 2 ] && grep -q -- '--metadata=enable-oslogin=TRUE' <<< "$man" && grep -q -- '--metadata-from-file=startup-script=' <<< "$man"; } || bad="$bad metadata-flags=$meta"
for want in Restart=on-failure KillMode=process RuntimeDirectory=himmel-worker RuntimeDirectoryMode=0700; do
    grep -q "^$want\$" <<< "$man" || bad="$bad unit-lacks-$want"
done
! grep -Eq 'sk-or-|sk-ant-|ghp_|github_pat_|tskey-|AKIA|AIza|ATATT' <<< "$man" || bad="$bad key-literal-in-output"
echo "secret bindings: $n_bind, metadata flags (OS Login + startup script): $meta, key literals in output: $(grep -Ec 'sk-or-|sk-ant-|ghp_|github_pat_|tskey-' <<< "$man")"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"

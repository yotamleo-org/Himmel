#!/usr/bin/env bash
# Promise: gcp-worker.sh refuses a raw key, binds only the one named secret, renders a restart-safe tmpfs-key unit and powers the idle VM off; gcloud and curl are stubs; Linux only (GNU stat, base64).
# Usage: bash scripts/station-ops/test-gcp-worker.sh   (exit 0 all passed, 1 at least one failed)
# shellcheck disable=SC2015  # `grep && ok || bad` is the pass/fail line; ok never fails
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SUT="$ROOT/scripts/station-ops/gcp-worker.sh"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

. "$ROOT/scripts/lib/himmel-tmp.sh"
T="$(himmel_tmp_mkdir gcp-worker-test)" || exit 1
unset XENV NOW OLD STUB_SA STUB_SECRET STUB_VM STUB_NESTED STUB_LABEL STUB_FAIL STUB_CREATE STUB_BIND
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

or_key="sk-or-""v1-$(printf '%040d' 7)"
ant_key="sk-ant-""api03-$(printf '%040d' 7)"
gh_key="ghp_""$(printf '%036d' 7)"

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
    *"instances create"*)
        sa_err="ERROR: (gcloud.compute.instances.create) Could not fetch resource:
 - The resource 'hw-x@p.iam.gserviceaccount.com' of type 'serviceAccount' was not found."
        case "${STUB_CREATE:-}" in
            sa-once) [ "$(grep -c '^GCLOUD compute instances create' "$STUB_LOG")" -gt 1 ] || { echo "$sa_err" >&2; exit 1; } ;;
            sa-always) echo "$sa_err" >&2; exit 1 ;;
            quota) echo "ERROR: (gcloud.compute.instances.create) Quota 'CPUS' exceeded." >&2; exit 1 ;;
            conflict) echo "ERROR: (gcloud.compute.instances.create) HTTPError 409: The resource already exists" >&2; exit 1 ;;
            conflict) echo "ERROR: (gcloud.compute.instances.create) HTTPError 409: The resource already exists" >&2; exit 1 ;;
        esac ;;
    *"add-iam-policy-binding"*)
        sa_err="ERROR: (gcloud.secrets.add-iam-policy-binding) INVALID_ARGUMENT: Service account hw-x@p.iam.gserviceaccount.com does not exist."
        case "${STUB_BIND:-}" in
            sa-once) [ "$(grep -c '^GCLOUD secrets add-iam-policy-binding' "$STUB_LOG")" -gt 1 ] || { echo "$sa_err" >&2; exit 1; } ;;
            denied) echo "ERROR: PERMISSION_DENIED: setIamPolicy" >&2; exit 1 ;;
            conflict-once) [ "$(grep -c '^GCLOUD secrets add-iam-policy-binding' "$STUB_LOG")" -gt 1 ] || { echo "ERROR: (gcloud.secrets.add-iam-policy-binding) HTTPError 409: There were concurrent policy changes." >&2; exit 1; } ;;
            aborted-once) [ "$(grep -c '^GCLOUD secrets add-iam-policy-binding' "$STUB_LOG")" -gt 1 ] || { echo "ERROR: (gcloud.secrets.add-iam-policy-binding) ABORTED: There were concurrent policy changes. Please retry the whole read-modify-write with exponential backoff." >&2; exit 1; } ;;
            conflict-always) echo "ERROR: (gcloud.secrets.add-iam-policy-binding) HTTPError 409: There were concurrent policy changes." >&2; exit 1 ;;
            conflict-once) [ "$(grep -c '^GCLOUD secrets add-iam-policy-binding' "$STUB_LOG")" -gt 1 ] || { echo "ERROR: (gcloud.secrets.add-iam-policy-binding) HTTPError 409: There were concurrent policy changes." >&2; exit 1; } ;;
            aborted-once) [ "$(grep -c '^GCLOUD secrets add-iam-policy-binding' "$STUB_LOG")" -gt 1 ] || { echo "ERROR: (gcloud.secrets.add-iam-policy-binding) ABORTED: There were concurrent policy changes. Please retry the whole read-modify-write with exponential backoff." >&2; exit 1; } ;;
            conflict-always) echo "ERROR: (gcloud.secrets.add-iam-policy-binding) HTTPError 409: There were concurrent policy changes." >&2; exit 1 ;;
        esac ;;
    *"instances delete"*) [ "${STUB_FAIL:-}" = delete ] && { echo "ERROR: PERMISSION_DENIED: deletion protection" >&2; exit 1; } ;;
    *"remove-iam-policy-binding"*) [ "${STUB_FAIL:-}" = bindinggone ] && { echo "ERROR: Policy binding with the specified principal, role, and condition not found!" >&2; exit 1; } ;;
    *"instances describe"*"value(labels)"*) echo "$STUB_LABEL" ;;
    *"instances describe"*"value(advancedMachineFeatures.enableNestedVirtualization)"*) echo "${STUB_NESTED:-}" ;;
    *"service-accounts create"*) [ "${STUB_SA:-}" != createfails ] || { echo "ERROR: ALREADY_EXISTS: Service account hw-x already exists" >&2; exit 1; } ;;
    *"service-accounts describe"*) [ "${STUB_SA:-}" = present ] || { echo "ERROR: NOT_FOUND" >&2; exit 1; } ;;
    *"secrets describe"*) [ "${STUB_SECRET:-}" = missing ] && { echo "ERROR: NOT_FOUND" >&2; exit 1; } ;;
    *"instances describe"*)
        case "${STUB_VM:-}" in
            RUNNING|TERMINATED|SUSPENDED) echo "$STUB_VM" ;;
            err) echo "ERROR: HTTPError 503: backend error" >&2; exit 1 ;;
            *) echo "ERROR: The resource 'projects/p/zones/z/instances/x' was not found" >&2; exit 1 ;;
        esac ;;
esac
exit 0
STUB
chmod +x "$T/gcloud"

sut() {
    : > "$T/log"
    # shellcheck disable=SC2086
    env -i PATH="$PATH" HOME="$T" TMPDIR="$T" GCLOUD="$T/gcloud" STUB_LOG="$T/log" \
        STUB_SA="${STUB_SA:-}" STUB_SECRET="${STUB_SECRET:-}" STUB_VM="${STUB_VM:-}" STUB_NESTED="${STUB_NESTED:-}" STUB_FAIL="${STUB_FAIL:-}" STUB_CREATE="${STUB_CREATE:-}" STUB_BIND="${STUB_BIND:-}" STUB_LABEL="${STUB_LABEL:-himmel-worker=proofing}" ${XENV:-} \
        bash "$SUT" "$@" > "$T/out" 2> "$T/err"
    rc=$?
    out="$(cat "$T/out")"
    err="$(cat "$T/err")"
}
has()  { grep -qF -- "$2" <<< "$1"; }
calls() { grep -c '^GCLOUD' "$T/log"; }
part() { awk -v p="$2" 'index($0, "cat > " p " <<") { f = 1; next } f && /^HIMMEL_EOF/ { exit } f' <<< "$1"; }

P=(--project demo-proj-123)

for bad_arg in "--repo-url https://x:$or_key@example.com/r.git" "--secret $ant_key" "--name $gh_key"; do
    # shellcheck disable=SC2086
    sut --dry-run "${P[@]}" up $bad_arg
    [ "$rc" = 2 ] && has "$err" "raw credential" && [ -z "$out" ] && ok "refuses key-shaped text: ${bad_arg%% *}" || bad "key-shaped text not refused: ${bad_arg%% *} (rc=$rc err=$err)"
done
for fl in --openrouter-key --api-key --token --password --secret-value --auth-key --metadata --metadata-from-file; do
    sut --dry-run "${P[@]}" up "$fl" value
    [ "$rc" = 2 ] && [ "$(calls)" = 0 ] && ok "refuses flag $fl" || bad "flag $fl not refused (rc=$rc)"
done
for v in ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY GITHUB_TOKEN GH_TOKEN JIRA_API_TOKEN TS_AUTHKEY; do
    XENV="$v=placeholder" sut --dry-run "${P[@]}" up
    [ "$rc" = 2 ] && has "$err" "$v" && [ -z "$out" ] && ok "refuses $v in the environment" || bad "$v in the environment not refused (rc=$rc)"
done
XENV="GCP_WORKER_REPO_URL=https://$or_key@example.com/r.git" sut --dry-run "${P[@]}" up
[ "$rc" = 2 ] && has "$err" "raw credential" && ok "refuses key-shaped text in a GCP_WORKER_ variable" || bad "GCP_WORKER_ value not refused (rc=$rc)"
sut "${P[@]}" up --repo-url "https://$or_key@example.com/r.git"
[ "$rc" = 2 ] && [ "$(calls)" = 0 ] && ok "a refused live up makes no gcloud call" || bad "refused live up reached gcloud (rc=$rc calls=$(calls))"
sut --dry-run "${P[@]}" frobnicate
[ "$rc" = 2 ] && ok "unknown command exits 2" || bad "unknown command rc=$rc"
sut --dry-run "${P[@]}" --bogus up
[ "$rc" = 2 ] && ok "unknown flag exits 2" || bad "unknown flag rc=$rc"

sut --dry-run "${P[@]}" up
[ "$rc" = 0 ] && [ "$(calls)" = 0 ] && ok "dry-run up exits 0 and calls no gcloud" || bad "dry-run up rc=$rc calls=$(calls) err=$err"
has "$out" "iam service-accounts create hw-himmel-proofing-worker" && ok "creates the dedicated service account" || bad "no service account create"
has "$out" "secrets add-iam-policy-binding himmel-openrouter-key" \
    && has "$out" "--role=roles/secretmanager.secretAccessor" \
    && has "$out" "--member=serviceAccount:hw-himmel-proofing-worker@demo-proj-123.iam.gserviceaccount.com" \
    && ok "binds secretAccessor on the one named secret to the worker SA" || bad "secret-scoped binding missing"
n_bind="$(grep -c 'add-iam-policy-binding' <<< "$out")"
[ "$n_bind" = 1 ] && ! grep -q 'projects add-iam-policy-binding' <<< "$out" && ok "the only IAM binding is secret-scoped (never project-wide)" || bad "unexpected IAM binding count $n_bind or a project-wide binding"
has "$out" "compute instances create himmel-proofing-worker" \
    && has "$out" "--service-account=hw-himmel-proofing-worker@demo-proj-123.iam.gserviceaccount.com" \
    && has "$out" "--metadata-from-file=startup-script=" && ok "VM runs as the worker SA with a startup script" || bad "VM create missing SA or startup script"
meta="$(grep -oE -- '--metadata[a-z-]*=[^ ]+' <<< "$out" | sed 's/=.*//' | sort | paste -sd, -)"
[ "$meta" = "--metadata,--metadata-from-file" ] && ok "metadata is one safe key plus the startup script" || bad "unexpected metadata flags: $meta"
has "$out" "--metadata=enable-oslogin=TRUE" && ok "OS Login on, no ssh-key metadata" || bad "no OS Login metadata"
if grep -Eq 'sk-or-|sk-ant-|ghp_|github_pat_|tskey-|AKIA|AIza|BEGIN [A-Z ]*PRIVATE KEY|ATATT' <<< "$out"; then bad "rendered output holds key-shaped text"; else ok "rendered output holds no key-shaped text"; fi
if grep -Eq '(ANTHROPIC|OPENAI|OPENROUTER)_API_KEY=[A-Za-z0-9]|GITHUB_TOKEN=|JIRA_API_TOKEN=' <<< "$out"; then bad "rendered output assigns a key variable"; else ok "rendered output assigns no key variable"; fi
has "$out" "--instance-termination-action" && bad "a standard VM must not carry a termination action" || ok "standard (non-spot) VM, no termination action"
has "$out" "tailscale up --ssh --hostname=himmel-proofing-worker" && ok "up prints the tailscale enrollment step" || bad "no tailscale step in up"

unit="$(part "$out" /etc/systemd/system/himmel-proofing-worker.service)"
for want in "Restart=on-failure" "KillMode=process" "RuntimeDirectory=himmel-worker" "RuntimeDirectoryMode=0700" \
    "User=himmel" "ExecStartPre=+/usr/local/libexec/himmel-worker/fetch-key.sh" "NoNewPrivileges=yes" "WantedBy=multi-user.target"; do
    has "$unit" "$want" && ok "unit has $want" || bad "unit lacks $want"
done
! grep -q '^Environment=' <<< "$unit" && ok "unit sets no Environment= (no key can be embedded)" || bad "unit sets Environment="
grep -Eq 'sk-|_KEY|TOKEN|SECRET=' <<< "$unit" && bad "unit holds a key-like literal" || ok "unit holds no key-like literal"
fetch="$(part "$out" /usr/local/libexec/himmel-worker/fetch-key.sh)"
has "$fetch" "chown himmel:himmel" && ok "fetch-key.sh hands the key to himmel when run as root" || bad "fetch-key.sh does not chown the key to himmel"
has "$fetch" "umask 077" && has "$fetch" "secretmanager.googleapis.com" && has "$fetch" "latest:access" && has "$fetch" "--config -" \
    && ok "fetch reads Secret Manager at runtime under umask 077, token off argv" || bad "fetch-key.sh shape wrong"
grep -q 'gcloud\|metadata-from-file\|--secret' <<< "$fetch" && bad "fetch-key.sh must not need gcloud" || ok "fetch-key.sh needs only curl, jq and the metadata server"
has "$unit" "User=himmel" && has "$unit" "ExecStartPre=+/usr/local/libexec/himmel-worker/fetch-key.sh" && ok "fetch-key.sh runs as root (ExecStartPre=+) while the worker runs as himmel" || bad "fetch-key.sh is not root-run"
! grep -q 'fetch-key.sh' <<< "$(part "$out" /usr/local/libexec/himmel-worker/run-worker.sh)" && ok "the himmel-run loop no longer fetches the key" || bad "run-worker.sh still fetches the key as himmel"
refresh="$(part "$out" /etc/systemd/system/himmel-worker-refresh.service)"
has "$refresh" "User=root" && has "$refresh" "ExecStart=-/usr/local/libexec/himmel-worker/fetch-key.sh" && has "$refresh" "ExecStart=/usr/local/libexec/himmel-worker/himmel-egress.sh" && ok "a root unit refreshes the key and the egress rules" || bad "root refresh unit missing"
has "$(part "$out" /etc/systemd/system/himmel-worker-refresh.timer)" "OnUnitActiveSec=30min" && has "$out" "systemctl enable --now himmel-worker-refresh.timer" && ok "the refresh timer is enabled" || bad "refresh timer missing"
egress="$(part "$out" /usr/local/libexec/himmel-worker/himmel-egress.sh)"
has "$egress" "iptables -A OUTPUT -d 169.254.169.254 -m owner --uid-owner himmel -j REJECT" && ok "the himmel uid is rejected from the metadata server" || bad "no metadata REJECT for the himmel uid"
has "$egress" "iptables -A OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS" && has "$egress" "-A HIMMEL_EGRESS -o tailscale0 -j ACCEPT" && has "$egress" "getent ahostsv4 openrouter.ai" \
    && has "$egress" "-A HIMMEL_EGRESS -d \$ip -p tcp --dport 443 -j ACCEPT" && has "$egress" "-A HIMMEL_EGRESS -j REJECT" && ok "himmel egress is openrouter.ai:443 and Tailscale only, everything else rejected" || bad "egress allowlist rules missing"
has "$egress" "-A HIMMEL_EGRESS6 -j REJECT" && has "$egress" "ip6tables -A OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS6" && ok "IPv6 egress of the himmel uid is closed" || bad "no ip6tables rule"
! grep -Eq '(-o [a-z0-9]+ ){2}|! -o .* ! -o' <<< "$egress" && ok "no rule repeats -o (iptables refuses two output interfaces in one rule)" || bad "a rule repeats -o"
has "$egress" "iptables-restore --noflush" && ! has "$egress" "iptables -F HIMMEL_EGRESS" && ok "the egress chain is replaced atomically, never flushed" || bad "egress chain is flushed non-atomically"
has "$unit" "ExecStartPre=+/usr/local/libexec/himmel-worker/himmel-egress.sh" && ok "the worker unit applies the egress rules before every start" || bad "worker unit does not apply egress rules at start"
iptl="$(grep -c '^/usr/local/libexec/himmel-worker/himmel-egress.sh$' <<< "$out")"
[ "$iptl" = 1 ] && ok "the bootstrap applies the egress rules" || bad "the bootstrap never runs himmel-egress.sh"
has "$out" "/etc/himmel-worker/worker.env" && has "$out" "IDLE_MINUTES=30" && has "$out" "MAX_TTL_HOURS=12" && ok "idle/TTL guardrail defaults are 30 minutes / 12 hours" || bad "guard defaults missing"
has "$out" "himmel-worker-guard.timer" && ok "guard timer installed" || bad "no guard timer"
has "$out" "systemctl restart himmel-proofing-worker.service" && ok "the worker restarts so a stale worker.env is never kept" || bad "worker not restarted after the env rewrite"
has "$out" "install.sh | sh" && ok "bootstrap installs tailscale" || bad "bootstrap lacks tailscale install"
. "$ROOT/scripts/machine-setup/installer-pins.sh"
[ "${NODE_VERSION%%.*}" = "$(tr -d '[:space:]v' < "$ROOT/.nvmrc")" ] && has "$out" "node-v$NODE_VERSION-linux-x64.tar.xz" && has "$out" "echo \"$NODE_TARBALL_SHA256 " && has "$out" "!= v$NODE_VERSION ] || ! /usr/local/bin/node /usr/local/bin/npm --version" && ! grep -Eq '^apt-get install .* (nodejs|npm)( |$)' <<< "$out" \
    && ok "the bootstrap installs the repo's pinned Node major, checked, not the distro one" || bad "bootstrap Node is not the pinned .nvmrc major"
has "$out" "claude-code-releases/$CLAUDE_VERSION/linux-x64/claude" && has "$out" "echo \"$CLAUDE_LINUX_X64_SHA256 " && ok "the bootstrap installs the pinned claude CLI, checked" || bad "bootstrap lacks the pinned claude CLI"
grep -Eq '^apt-get install .* bubblewrap gh ' <<< "$out" && has "$(part "$out" /etc/apparmor.d/bwrap)" "userns," && has "$out" "apparmor_parser -r /etc/apparmor.d/bwrap" \
    && ok "the bootstrap installs gh and a bwrap allowed to create user namespaces" || bad "bootstrap lacks gh, bwrap or its AppArmor profile"
grep -qxF 'ln -sfn bun /usr/local/bin/bunx' <<< "$out" && ok "the bootstrap links bunx beside bun" || bad "bootstrap does not link bunx"
guard_unit="$(part "$out" /etc/systemd/system/himmel-worker-guard.service)"
has "$guard_unit" "Type=oneshot" && ok "guard is a oneshot unit" || bad "guard unit not oneshot"

sut "${P[@]}" --print-tailscale-cmd
[ "$rc" = 0 ] && [ "$(calls)" = 0 ] && has "$out" "tailscale up --ssh --hostname=himmel-proofing-worker" && has "$out" "install.sh | sh" \
    && ok "--print-tailscale-cmd prints install + enroll with no gcloud call" || bad "tailscale cmd output wrong (rc=$rc)"
grep -qiE 'auth-?key|tskey' <<< "$out" && bad "tailscale step carries an auth key" || ok "tailscale enrolment is by login URL, no auth key"

sut --dry-run "${P[@]}" status
has "$out" "instances describe himmel-proofing-worker" && has "$out" "secrets get-iam-policy himmel-openrouter-key" && [ "$(calls)" = 0 ] && ok "dry-run status" || bad "dry-run status wrong"
sut --dry-run "${P[@]}" stop
has "$out" "instances stop himmel-proofing-worker" && [ "$(calls)" = 0 ] && ok "dry-run stop" || bad "dry-run stop wrong"
sut --dry-run "${P[@]}" down
has "$out" "instances delete himmel-proofing-worker" && has "$out" "secrets remove-iam-policy-binding himmel-openrouter-key" \
    && has "$out" "service-accounts delete hw-himmel-proofing-worker@demo-proj-123.iam.gserviceaccount.com" && [ "$(calls)" = 0 ] && ok "dry-run down" || bad "dry-run down wrong"
! has "$out" "gcloud secrets delete" && ok "down never deletes the secret itself" || bad "down deletes the secret"

STUB_VM=none STUB_SA="" sut "${P[@]}" up
log="$(cat "$T/log")"
[ "$rc" = 0 ] && has "$log" "iam service-accounts create hw-himmel-proofing-worker" && has "$log" "secrets add-iam-policy-binding himmel-openrouter-key" && has "$log" "instances create himmel-proofing-worker" \
    && ok "live up creates SA, binding, VM" || bad "live up wrong (rc=$rc err=$err)"
has "$log" "FILE startup-script <<" && ! grep -Eq 'sk-or-|sk-ant-|ghp_|tskey-' <<< "$log" && ok "the startup-script file the stub received holds no key" || bad "startup file missing or holds a key"
! grep -q 'projects add-iam-policy-binding' <<< "$log" && ok "live up never binds project-wide" || bad "live up bound project-wide"
STUB_SA=present STUB_VM=RUNNING sut "${P[@]}" up
! has "$(cat "$T/log")" "instances create" && ! has "$(cat "$T/log")" "service-accounts create" && [ "$rc" = 0 ] && ok "up on a running worker creates nothing" || bad "up on running worker recreated (rc=$rc)"
STUB_SA=present STUB_VM=TERMINATED sut "${P[@]}" up
has "$(cat "$T/log")" "instances start himmel-proofing-worker" && ! has "$(cat "$T/log")" "instances create" && ok "up on a stopped worker starts it" || bad "up on stopped worker wrong"
STUB_SA=present STUB_SECRET=missing STUB_VM=none sut "${P[@]}" up
[ "$rc" != 0 ] && ! has "$(cat "$T/log")" "instances create" && has "$err" "gcloud secrets create himmel-openrouter-key" && ok "up refuses when the secret is absent and says how to create it" || bad "up with missing secret wrong (rc=$rc)"
STUB_SA=present STUB_VM=err sut "${P[@]}" up
[ "$rc" != 0 ] && ! has "$(cat "$T/log")" "instances create" && ok "a failed lookup is never read as absence" || bad "lookup error treated as absent"
sut up
[ "$rc" != 0 ] && has "$err" "GCP_WORKER_PROJECT" && [ "$(calls)" = 0 ] && ok "live up needs a project" || bad "live up without project rc=$rc"
sut "${P[@]}" stop
has "$(cat "$T/log")" "instances stop himmel-proofing-worker" && [ "$rc" = 0 ] && ok "live stop" || bad "live stop wrong"
sut "${P[@]}" down
log="$(cat "$T/log")"
has "$log" "instances delete himmel-proofing-worker" && has "$log" "secrets remove-iam-policy-binding himmel-openrouter-key" && has "$log" "service-accounts delete" && ok "live down" || bad "live down wrong"
sut "${P[@]}" status
has "$(cat "$T/log")" "instances describe himmel-proofing-worker" && ok "live status" || bad "live status wrong"

STUB_SA=present STUB_VM=SUSPENDED sut "${P[@]}" up
has "$(cat "$T/log")" "instances resume himmel-proofing-worker" && ! has "$(cat "$T/log")" "instances start" && ok "up on a suspended worker resumes it" || bad "suspended worker not resumed"
STUB_SA=present STUB_VM=RUNNING sut "${P[@]}" up --max-ttl-hours 6
log="$(cat "$T/log")"
has "$log" "instances add-metadata himmel-proofing-worker" && has "$log" "MAX_TTL_HOURS=6" && has "$out" "next boot" && ok "up on an existing worker refreshes its startup script" || bad "existing worker's startup script not refreshed"
STUB_LABEL="env=other" sut "${P[@]}" down
! has "$(cat "$T/log")" "instances delete" && ! has "$(cat "$T/log")" "service-accounts delete" && [ "$rc" != 0 ] && has "$err" "not a himmel proofing worker" && ok "down refuses an unlabeled VM of the same name" || bad "down touched an unlabeled VM (rc=$rc)"
for lbl in "env=other" "himmel-worker=proofing-backup" "not-himmel-worker=proofing"; do
    STUB_LABEL="$lbl" sut "${P[@]}" down
    ! has "$(cat "$T/log")" "instances delete" && [ "$rc" != 0 ] && ok "down refuses the label '$lbl'" || bad "down accepted the label '$lbl'"
done
STUB_SA=present STUB_VM=RUNNING STUB_LABEL="env=other" sut "${P[@]}" up
! has "$(cat "$T/log")" "add-metadata" && ! has "$(cat "$T/log")" "add-iam-policy-binding" && [ "$rc" != 0 ] && has "$err" "not a himmel proofing worker" && ok "up never rewrites the startup script of an unlabeled VM" || bad "up touched an unlabeled VM (rc=$rc)"
STUB_LABEL="env=other" sut "${P[@]}" stop
! has "$(cat "$T/log")" "instances stop" && [ "$rc" != 0 ] && ok "stop refuses an unlabeled VM of the same name" || bad "stop touched an unlabeled VM (rc=$rc)"
STUB_LABEL="env=a;himmel-worker=proofing;x=y" sut "${P[@]}" down
has "$(cat "$T/log")" "instances delete" && ok "down accepts the label among others" || bad "down refused a valid multi-label VM"
STUB_FAIL=delete sut "${P[@]}" down
log="$(cat "$T/log")"
[ "$rc" != 0 ] && ! has "$log" "remove-iam-policy-binding" && ! has "$log" "service-accounts delete" && ok "a failed VM delete leaves the binding and service account" || bad "down revoked access after a failed VM delete (rc=$rc)"
STUB_FAIL=bindinggone sut "${P[@]}" down
[ "$rc" = 0 ] && has "$(cat "$T/log")" "service-accounts delete" && ok "a repeated down tolerates an already-removed binding" || bad "repeated down failed (rc=$rc err=$err)"
sut --dry-run "${P[@]}" up --name worker-two
has "$out" "iam service-accounts create hw-worker-two" && has "$out" "--member=serviceAccount:hw-worker-two@demo-proj-123" && ok "each worker name gets its own service account" || bad "service account not per worker"
sut --dry-run "${P[@]}" up --api-key=abc123
[ "$rc" = 2 ] && ! has "$err" "abc123" && ok "a refusal never echoes the offered value" || bad "refusal echoed the value (err=$err)"
sut --dry-run "${P[@]}" abc123value
[ "$rc" = 2 ] && ! has "$err" "abc123value" && ok "an unknown command is not echoed" || bad "unknown command echoed"

for knob in "--idle-minutes 0" "--idle-minutes abc" "--max-ttl-hours 0" "--max-ttl-hours 999" "--name Bad_Name" "--name ab" "--name abcdefghijklmnopqrstuvwxyz" "--zone nowhere"; do
    # shellcheck disable=SC2086
    sut --dry-run "${P[@]}" up $knob
    [ "$rc" = 2 ] && ok "rejects $knob" || bad "$knob accepted (rc=$rc)"
done
sut --dry-run "${P[@]}" up --idle-minutes 45 --max-ttl-hours 6 --name wrk1
has "$out" "IDLE_MINUTES=45" && has "$out" "MAX_TTL_HOURS=6" && has "$out" "instances create wrk1" && ok "knobs flow into the render" || bad "knobs did not flow"
XENV="GCP_WORKER_DISK_GB=0100" sut --dry-run "${P[@]}" up --idle-minutes 045 --max-ttl-hours 08
has "$out" "IDLE_MINUTES=45" && has "$out" "MAX_TTL_HOURS=8" && has "$out" "--boot-disk-size=100GB" && ok "leading zeros are normalised, never read as octal" || bad "leading zeros leaked into the render"
sut --dry-run "${P[@]}" up
guard_at="$(grep -n 'enable --now himmel-worker-guard.timer' <<< "$out" | head -1 | cut -d: -f1)"
apt_at="$(grep -n '^apt-get update' <<< "$out" | head -1 | cut -d: -f1)"
[ -n "$guard_at" ] && [ -n "$apt_at" ] && [ "$guard_at" -lt "$apt_at" ] && ok "the spend guard is armed before any fallible install step" || bad "guard armed at line '$guard_at', apt at '$apt_at'"
sut --dry-run "${P[@]}" up --repo-url https://example.com/r.git
clone_at="$(grep -n 'git clone' <<< "$out" | head -1 | cut -d: -f1)"
guard_at="$(grep -n 'enable --now himmel-worker-guard.timer' <<< "$out" | head -1 | cut -d: -f1)"
[ -n "$clone_at" ] && [ "$guard_at" -lt "$clone_at" ] && ok "the spend guard is armed before the clone" || bad "clone ordered before the guard"
restart_at="$(grep -n 'systemctl restart himmel-proofing-worker.service' <<< "$out" | head -1 | cut -d: -f1)"
[ -n "$clone_at" ] && [ -n "$restart_at" ] && [ "$clone_at" -lt "$restart_at" ] && ok "the clone runs before the worker starts and its egress lock applies" || bad "clone at '$clone_at' is not before the worker restart at '$restart_at'"

sut --dry-run "${P[@]}" up
part "$out" /usr/local/libexec/himmel-worker/fetch-key.sh > "$T/fetch-key.sh"
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
printf 'CURL %s\n' "$*" >> "$STUB_CURL_LOG"
case "$*" in
    *metadata.google.internal*) echo '{"access_token":"tok-abc-123"}' ;;
    *--config*) cat > "$STUB_CURL_STDIN"; printf '{"payload":{"data":"%s"}}\n' "$(printf '%s' "$FAKE_KEY" | base64 -w0)" ;;
esac
STUB
chmod +x "$T/bin/curl"
mkdir -p "$T/run"
chmod 700 "$T/run"
fk() { env PATH="$T/bin:$PATH" STUB_CURL_LOG="$T/curl.log" STUB_CURL_STDIN="$T/curl.stdin" FAKE_KEY="$or_key" RUNTIME_DIRECTORY="$T/run" WORKER_PROJECT=demo-proj-123 WORKER_SECRET_NAME=himmel-openrouter-key bash "$T/fetch-key.sh"; }
: > "$T/curl.log"
fk
mode="$(stat -c %a "$T/run/openrouter-key" 2> /dev/null)" # gnu-ok: Linux-only suite
[ "$mode" = 600 ] && [ "$(cat "$T/run/openrouter-key")" = "$or_key" ] && ok "fetch writes the key to a 0600 file in the runtime dir" || bad "fetched key file wrong (mode=$mode)"
grep -q 'projects/demo-proj-123/secrets/himmel-openrouter-key/versions/latest:access' "$T/curl.log" && ok "fetch reads that one secret's latest version" || bad "fetch URL wrong"
grep -q 'tok-abc-123' "$T/curl.log" && bad "the token reached curl's argv" || ok "the token never reaches argv"
grep -q 'Authorization: Bearer tok-abc-123' "$T/curl.stdin" && ok "the token travels on curl's stdin config" || bad "token not on stdin"
[ -z "$(find "$T/run" -name '.key.*')" ] && ok "no temp file is left behind" || bad "temp file left behind"

cat > "$T/bin/id" <<'STUB'
#!/bin/sh
[ "$1" != -u ] || echo 0
STUB
cat > "$T/bin/chown" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}" >> "$STUB_CHOWN_LOG"
stat -c %a "$(dirname "${@: -1}")" >> "$STUB_CHOWN_LOG" # gnu-ok: Linux-only suite
STUB
chmod +x "$T/bin/id" "$T/bin/chown"
rm -f "$T/run/openrouter-key"
mkdir -p "$T/victim"
ln -s "$T/victim" "$T/run/openrouter-key"
: > "$T/chown.log"
STUB_CHOWN_LOG="$T/chown.log" fk
staged="$(head -1 "$T/chown.log")"
case "$staged" in
    "$T/run-staging/.key."*) [ "$(sed -n 2p "$T/chown.log")" = 700 ] && ok "the key is staged and chowned in a 0700 directory beside the runtime dir" || bad "staging dir is not 0700" ;;
    *) bad "root chowns a temp file outside the root-only staging dir: $staged" ;;
esac
[ -f "$T/run/openrouter-key" ] && [ ! -L "$T/run/openrouter-key" ] && [ -z "$(ls -A "$T/victim")" ] && ok "a symlink planted at the key path is replaced, never followed" || bad "a planted symlink was followed"
! grep -Eq "(temp|chown|>)[^|;]*\"\\\$dir/" <<< "$fetch" && has "$fetch" "mv -fT \"\$tmp\" \"\$dir/openrouter-key\"" && ok "fetch-key.sh only renames into the himmel-writable dir" || bad "fetch-key.sh creates or writes inside the himmel-writable dir"
rm -rf "$T/bin/id" "$T/bin/chown" "$T/victim" "$T/run/openrouter-key"
cat > "$T/bin/curl" <<'STUB'
#!/usr/bin/env bash
case "$*" in *metadata.google.internal*) echo '{"access_token":"t"}' ;; *) echo '{"error":"denied"}'; exit 22 ;; esac
STUB
if fk 2> /dev/null; then bad "fetch succeeded on a Secret Manager error"; else ok "fetch fails on a Secret Manager error"; fi
[ ! -e "$T/run/openrouter-key" ] && [ -z "$(find "$T/run" -name '.key.*')" ] && ok "a failed fetch leaves no key file or temp" || bad "a failed fetch left files"

part "$out" /usr/local/libexec/himmel-worker/idle-guard.sh > "$T/guard.sh"
part "$out" /usr/local/libexec/himmel-worker/himmel-egress.sh > "$T/egress.sh"
part "$out" /usr/local/libexec/himmel-worker/run-worker.sh > "$T/run-worker.sh"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"
printf '#!/bin/sh\n' > "$T/bin/who"
chmod +x "$T/bin/pgrep" "$T/bin/who"
guard() {
    rm -f "$T/off"
    [ -z "${OLD:-}" ] || { mkdir -p "$T/gstate"; echo 1 > "$T/gstate/idle-since"; }
    printf '%s 0\n' "$1" > "$T/uptime"
    printf '%s 0 0 1/100 1\n' "$2" > "$T/loadavg"
    env PATH="$T/bin:$PATH" IDLE_MINUTES=30 MAX_TTL_HOURS=12 GUARD_UPTIME="$T/uptime" GUARD_LOADAVG="$T/loadavg" \
        GUARD_STATE_DIR="$T/gstate" GUARD_BUSY_DIR="$T/gbusy" GUARD_POWEROFF="touch $T/off" GUARD_NOW="${NOW:-1000000}" bash "$T/guard.sh" > /dev/null 2>&1
    grc=$?
    off=no
    [ -e "$T/off" ] && off=yes
}
mkdir -p "$T/gbusy" "$T/gstate"
guard 60 0.00
[ "$off" = no ] && ok "guard: first idle tick starts the clock, no poweroff" || bad "guard powered off on the first idle tick"
NOW=$((1000000 + 29 * 60)) guard 2000 0.00
[ "$off" = no ] && ok "guard: 29 idle minutes, no poweroff" || bad "guard powered off at 29 minutes"
NOW=$((1000000 + 31 * 60)) guard 2000 0.00
[ "$off" = yes ] && ok "guard: 31 idle minutes powers off" || bad "guard did not power off after 31 idle minutes"
NOW=$((1000000 + 40 * 60)) guard 2000 2.50
[ "$off" = no ] && [ ! -e "$T/gstate/idle-since" ] && ok "guard: load resets the idle clock" || bad "guard ignored load"
printf '#!/bin/sh\necho himmel pts/0\n' > "$T/bin/who"
OLD=1 guard 2000 0.00
[ "$off" = no ] && [ "$grc" = 0 ] && ok "guard: a logged-in session is busy" || bad "guard ignored a login"
printf '#!/bin/sh\n' > "$T/bin/who"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/pgrep"
OLD=1 guard 2000 0.00
[ "$off" = no ] && [ "$grc" = 0 ] && ok "guard: a tmux server is busy" || bad "guard ignored tmux"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"
sleep 60 & spid=$!
touch "$T/gbusy/busy.$spid"
OLD=1 guard 2000 0.00
[ "$off" = no ] && [ "$grc" = 0 ] && ok "guard: a live himmel-proof marker is busy" || bad "guard ignored a live busy marker"
kill "$spid" 2> /dev/null
wait "$spid" 2> /dev/null
rm -f "$T/gstate/idle-since"
NOW=$((1000000 + 60 * 60)) guard 2000 0.00
NOW=$((1000000 + 100 * 60)) guard 2000 0.00
[ "$off" = yes ] && ok "guard: a dead busy marker no longer counts" || bad "guard honoured a dead busy marker"
guard $((12 * 3600 + 1)) 5.00
[ "$off" = yes ] && ok "guard: max TTL powers off even when busy" || bad "guard ignored the max TTL"
guard $((11 * 3600)) 5.00
[ "$off" = no ] && ok "guard: under the TTL and busy stays up" || bad "guard powered off under the TTL"

wrap="$(part "$out" /usr/local/bin/himmel-proof)"
has "$wrap" "dir=/run/himmel-worker" && has "$wrap" "openrouter-key" && has "$wrap" "busy." && ok "himmel-proof reads the tmpfs key and drops a busy marker" || bad "himmel-proof wrapper shape wrong"
awk '/^### startup-script/{f=1;next} /^### end/{f=0} f' <<< "$out" > "$T/boot.sh"
bash -n "$SUT" 2> /dev/null && bash -n "$T/boot.sh" 2> /dev/null && ok "gcp-worker.sh and the rendered bootstrap parse" || bad "script or bootstrap does not parse"
if command -v shellcheck > /dev/null 2>&1; then
    shellcheck -x "$SUT" "$T/boot.sh" "$T/fetch-key.sh" "$T/guard.sh" "$T/egress.sh" "$T/run-worker.sh" > "$T/sc.out" 2>&1 && ok "shellcheck clean (script, bootstrap, rendered in-VM scripts)" || { bad "shellcheck findings"; cat "$T/sc.out" >&2; }
fi

N=(--nested --machine n2-standard-4)
sut --nested --machine e2-standard-4 "${P[@]}" --dry-run up
[ "$rc" = 2 ] && has "$err" "nested needs an N2 or N4D machine" && [ "$(calls)" = 0 ] && ok "nested refuses e2-* before any gcloud call" || bad "nested e2 not refused (rc=$rc err=$err)"
sut --nested --machine e2-standard-4 "${P[@]}" up
[ "$rc" = 2 ] && has "$err" "nested needs an N2 or N4D machine" && [ "$(calls)" = 0 ] && ok "a live nested e2-* up makes no gcloud call" || bad "live nested e2 reached gcloud (rc=$rc calls=$(calls))"
sut "${N[@]}" "${P[@]}" --dry-run up
has "$out" "--enable-nested-virtualization" && has "$out" "--max-run-duration=12h" && has "$out" "--instance-termination-action=DELETE" \
    && [ "$rc" = 0 ] && ok "nested create carries the three flags" || bad "nested flags missing (rc=$rc err=$err)"
STUB_VM=RUNNING sut "${N[@]}" "${P[@]}" up
log="$(cat "$T/log")"
[ "$rc" = 2 ] && has "$err" "no nested virtualization: run down first" && has "$log" "instances describe" \
    && ! grep -Eq 'add-metadata|instances start|instances create|instances resume|delete|add-iam-policy-binding|service-accounts create' <<< "$log" \
    && ok "nested up refuses an existing non-nested instance and changes nothing" || bad "nested up touched a non-nested instance (rc=$rc err=$err)"
STUB_SA=present STUB_VM=TERMINATED STUB_NESTED=True sut "${N[@]}" "${P[@]}" up
log="$(cat "$T/log")"
[ "$rc" = 0 ] && has "$log" "instances add-metadata" && has "$log" "instances start himmel-proofing-worker" && ! has "$log" "instances create" \
    && ok "a repeated nested up starts the existing nested instance" || bad "repeated nested up wrong (rc=$rc err=$err)"
STUB_SA=present STUB_VM=RUNNING STUB_NESTED=True sut "${N[@]}" "${P[@]}" --run-token t0k3n up
log="$(cat "$T/log")"
[ "$rc" = 2 ] && has "$err" "--run-token needs a fresh VM" && ! grep -Eq 'add-metadata|instances start|instances create|add-iam-policy-binding|service-accounts create' <<< "$log" \
    && ok "a run-token up never adopts an existing instance" || bad "run-token up touched an existing instance (rc=$rc err=$err)"
STUB_SA=createfails STUB_VM=none sut "${N[@]}" "${P[@]}" --run-token t0k3n up
log="$(cat "$T/log")"
[ "$rc" != 0 ] && has "$err" "service account create failed" && has "$log" "service-accounts create" && has "$log" "--description=himmel-run=t0k3n" \
    && ! has "$log" "add-iam-policy-binding" && ! has "$log" "instances create" \
    && ok "a failed exclusive create stops up before the binding and the VM" || bad "run-token up continued past a failed create (rc=$rc err=$err)"
STUB_SA=present STUB_VM=none sut "${N[@]}" "${P[@]}" --run-token t0k3n up
log="$(cat "$T/log")"
[ "$rc" = 0 ] && has "$log" "service-accounts create hw-himmel-proofing-worker" && ! has "$log" "service-accounts describe" \
    && has "$log" "--labels=himmel-worker=proofing,himmel-run=t0k3n" \
    && ok "run-token up always creates its account and labels the VM" || bad "run-token up wrong (rc=$rc err=$err)"
sut "${P[@]}" --run-token t0k3n --dry-run up
[ "$rc" = 2 ] && has "$err" "--run-token needs --nested" && ok "--run-token without --nested is refused" || bad "bare --run-token accepted (rc=$rc)"
sut "${N[@]}" "${P[@]}" --run-token 'Bad,Token' --dry-run up
[ "$rc" = 2 ] && has "$err" "bad run token" && ok "a run token that is not label-safe is refused" || bad "unsafe run token accepted (rc=$rc)"
sut "${N[@]}" "${P[@]}" down
[ "$rc" = 2 ] && [ "$(calls)" = 0 ] && has "$err" "--nested applies to up only" && ok "--nested applies to up only" || bad "nested down accepted (rc=$rc)"

creates() { grep -c '^GCLOUD compute instances create' "$T/log"; }
STUB_CREATE=sa-once STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 0 ] && [ "$(creates)" = 2 ] && has "$err" "retry 1 of 12 in 0s" && ok "up retries an instance create while the new service account propagates" || bad "SA retry: rc=$rc creates=$(creates) err=$err"
STUB_CREATE=quota STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(creates)" = 1 ] && has "$err" "Quota 'CPUS' exceeded" && ok "any other create error fails at once" || bad "quota error: rc=$rc creates=$(creates) err=$err"
STUB_CREATE=sa-always STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0 GCP_WORKER_SA_RETRIES=2" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(creates)" = 3 ] && has "$err" "of type 'serviceAccount' was not found" && has "$err" "instances create failed" \
    && ok "a service account that never appears fails after the retry limit" || bad "SA exhaustion: rc=$rc creates=$(creates) err=$err"
STUB_CREATE=sa-always STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(creates)" = 13 ] && ok "the default retry budget is 12" || bad "default budget: rc=$rc creates=$(creates)"
binds() { grep -c '^GCLOUD secrets add-iam-policy-binding' "$T/log"; }
STUB_BIND=sa-once STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 0 ] && [ "$(binds)" = 2 ] && [ "$(creates)" = 1 ] && has "$err" "retry 1 of 12" && ok "up retries the secret binding while the new service account propagates" || bad "bind retry: rc=$rc binds=$(binds) err=$err"
STUB_BIND=denied STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(binds)" = 1 ] && [ "$(creates)" = 0 ] && has "$err" "secret binding failed" && ok "any other binding error fails at once" || bad "bind denied: rc=$rc binds=$(binds) err=$err"
for mode in conflict-once aborted-once; do
    STUB_BIND=$mode STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
    [ "$rc" = 0 ] && [ "$(binds)" = 2 ] && [ "$(creates)" = 1 ] && has "$err" "retry 1 of 12" && ok "up retries a secret binding after a $mode 409" || bad "$mode: rc=$rc binds=$(binds) err=$err"
done
STUB_BIND=conflict-always STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0 GCP_WORKER_SA_RETRIES=2" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(binds)" = 3 ] && [ "$(creates)" = 0 ] && ok "a conflict that never clears fails after the retry limit" || bad "409 exhaustion: rc=$rc binds=$(binds) err=$err"
STUB_CREATE=conflict STUB_VM=none XENV="GCP_WORKER_SA_SLEEP=0" sut "${P[@]}" up
[ "$rc" = 1 ] && [ "$(creates)" = 1 ] && ok "a 409 on the instance create is not retried" || bad "create 409: rc=$rc creates=$(creates) err=$err"

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
[ "$fails" -eq 0 ]

#!/usr/bin/env bash
# gcp-worker.sh -- a persistent, systemd-daemonized GCP proofing worker VM whose only secret is one Secret Manager OpenRouter key, fetched at runtime into tmpfs.
# Usage: bash scripts/station-ops/gcp-worker.sh [--dry-run] [--project P] [--zone Z] [--name N] [--secret S] [--machine T] [--idle-minutes M] [--max-ttl-hours H] [--repo-url U] [--repo-ref R] [--nested [--run-token T]] up|status|stop|down | --print-tailscale-cmd
# Exit codes: 0 ok; 1 a gcloud step or the local startup-script write failed, or a VM without the worker label was left alone; 2 usage, or a raw credential or metadata injection refused (fail-closed); 3 rendered text held key-shaped content.
set -uo pipefail

CRED_RE='sk-or-|sk-ant-|sk-proj-|ghp_|gho_|ghs_|ghu_|github_pat_|tskey-|AKIA[0-9A-Z]{8}|AIza[0-9A-Za-z_-]{20}|ATATT|xox[abprs]-|BEGIN [A-Z ]*PRIVATE KEY'
FORBIDDEN_ENV="ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY GITHUB_TOKEN GH_TOKEN JIRA_API_TOKEN TS_AUTHKEY TAILSCALE_AUTHKEY"
GCLOUD="${GCLOUD:-gcloud}"
HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUN_VERSION=1.4.5
BUN_SHA256=94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb
# shellcheck source=../machine-setup/installer-pins.sh
. "$HERE/../machine-setup/installer-pins.sh" || { echo "gcp-worker: cannot load scripts/machine-setup/installer-pins.sh" >&2; exit 1; }

PROJECT="${GCP_WORKER_PROJECT:-}"
ZONE="${GCP_WORKER_ZONE:-us-central1-a}"
NAME="${GCP_WORKER_NAME:-himmel-proofing-worker}"
SECRET="${GCP_WORKER_SECRET:-himmel-openrouter-key}"
MACHINE="${GCP_WORKER_MACHINE:-e2-standard-4}"
DISK_GB="${GCP_WORKER_DISK_GB:-100}"
IDLE="${GCP_WORKER_IDLE_MINUTES:-30}"
TTL="${GCP_WORKER_MAX_TTL_HOURS:-12}"
REPO_URL="${GCP_WORKER_REPO_URL:-}"
REPO_REF="${GCP_WORKER_REPO_REF:-main}"
DRY=0 TS_ONLY=0 NESTED=0 RUN_TOKEN="" cmd=""

die() { echo "gcp-worker: $1" >&2; exit "${2:-1}"; }

guard_inputs() {
    local a n v
    for n in $FORBIDDEN_ENV; do
        v="${!n:-}"
        [ -z "$v" ] || die "refusing: $n is set in the environment; the worker takes no raw key (run with env -u $n)" 2
    done
    for a in "$@"; do
        ! grep -Eq -- "$CRED_RE" <<< "$a" || die "refusing a raw credential in the arguments; the worker reads its key from Secret Manager at runtime" 2
    done
    for n in $(compgen -v GCP_WORKER_); do
        ! grep -Eq -- "$CRED_RE" <<< "${!n}" || die "refusing a raw credential in $n; the worker reads its key from Secret Manager at runtime" 2
    done
}

assert_clean() {
    ! grep -Eq -- "$CRED_RE" <<< "$1" || die "refusing: the rendered $2 holds key-shaped text" 3
}

parse() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) DRY=1; shift ;;
            --nested) NESTED=1; shift ;;
            --run-token)
                [ $# -ge 2 ] || die "$1 needs a value" 2
                RUN_TOKEN=$2; shift 2 ;;
            --print-tailscale-cmd) TS_ONLY=1; shift ;;
            --project|--zone|--name|--secret|--machine|--idle-minutes|--max-ttl-hours|--repo-url|--repo-ref)
                [ $# -ge 2 ] || die "$1 needs a value" 2
                case "$1" in
                    --project) PROJECT=$2 ;;
                    --zone) ZONE=$2 ;;
                    --name) NAME=$2 ;;
                    --secret) SECRET=$2 ;;
                    --machine) MACHINE=$2 ;;
                    --idle-minutes) IDLE=$2 ;;
                    --max-ttl-hours) TTL=$2 ;;
                    --repo-url) REPO_URL=$2 ;;
                    --repo-ref) REPO_REF=$2 ;;
                esac
                shift 2 ;;
            --*key*|--*token*|--*password*|--*secret-value*|--metadata|--metadata-from-file)
                die "refusing ${1%%=*}: the worker takes no raw credential and no metadata injection; its key lives in Secret Manager" 2 ;;
            -*) die "unknown flag ${1%%=*}" 2 ;;
            up|status|stop|down) [ -z "$cmd" ] || die "one command only" 2; cmd=$1; shift ;;
            *) die "unknown command (the commands are up, status, stop, down)" 2 ;;
        esac
    done
}

validate() {
    if [ -z "$PROJECT" ]; then
        [ "$DRY" -eq 1 ] || [ "$TS_ONLY" -eq 1 ] || die "set GCP_WORKER_PROJECT or pass --project" 2
        PROJECT=example-project
    fi
    [[ $PROJECT =~ ^[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] || die "bad project id '$PROJECT'" 2
    [[ $ZONE =~ ^[a-z]+-[a-z]+[0-9]+-[a-z]$ ]] || die "bad zone '$ZONE'" 2
    [[ $NAME =~ ^[a-z][-a-z0-9]{1,22}[a-z0-9]$ ]] || die "bad VM name '$NAME' (3..24 lowercase letters, digits and hyphens)" 2
    SA_ID="hw-$NAME"
    [[ $SECRET =~ ^[A-Za-z0-9_-]{1,255}$ ]] || die "bad secret name '$SECRET'" 2
    [[ $MACHINE =~ ^[a-z0-9-]+$ ]] || die "bad machine type '$MACHINE'" 2
    [[ $DISK_GB =~ ^[0-9]+$ ]] && [ "$DISK_GB" -ge 20 ] && [ "$DISK_GB" -le 1000 ] || die "disk size must be 20..1000 GB" 2
    [[ $IDLE =~ ^[0-9]+$ ]] && [ "$IDLE" -ge 5 ] && [ "$IDLE" -le 1440 ] || die "--idle-minutes must be 5..1440" 2
    [[ $TTL =~ ^[0-9]+$ ]] && [ "$TTL" -ge 1 ] && [ "$TTL" -le 72 ] || die "--max-ttl-hours must be 1..72" 2
    [[ $REPO_URL =~ ^(https://[A-Za-z0-9._~/-]+)?$ ]] || die "--repo-url must be a plain https URL with no userinfo or query" 2
    [[ $REPO_REF =~ ^[A-Za-z0-9._/-]+$ ]] || die "bad --repo-ref '$REPO_REF'" 2
    if [ "$NESTED" -eq 1 ]; then
        [ "$cmd" = up ] || die "--nested applies to up only" 2
        [[ $MACHINE != e2-* ]] || die "nested needs an N2 or N4D machine" 2
    fi
    if [ -n "$RUN_TOKEN" ]; then
        [ "$NESTED" -eq 1 ] || die "--run-token needs --nested" 2
        [[ $RUN_TOKEN =~ ^[a-z0-9][a-z0-9_-]{0,62}$ ]] || die "bad run token (label-safe: a-z, 0-9, _ and -, 1..63)" 2
    fi
    SA="$SA_ID@$PROJECT.iam.gserviceaccount.com"
    DISK_GB=$((10#$DISK_GB)) IDLE=$((10#$IDLE)) TTL=$((10#$TTL))
}

run() {
    if [ "$DRY" -eq 1 ]; then
        printf '+ gcloud'
        printf ' %q' "$@"
        printf '\n'
        return 0
    fi
    "$GCLOUD" "$@"
}

run_tolerant() {
    local o
    if [ "$DRY" -eq 1 ]; then run "$@"; return 0; fi
    o="$("$GCLOUD" "$@" 2>&1)" && return 0
    ! grep -Eq 'NOT_FOUND|[Nn]ot found|does not exist' <<< "$o" || return 0
    echo "$o" >&2
    return 1
}

exists() {
    LOOKUP="$("$GCLOUD" "$@" 2>&1)" && return 0
    ! grep -Eq 'NOT_FOUND|was not found|does not exist' <<< "$LOOKUP" || return 1
    die "lookup failed, refusing to read it as absence: $LOOKUP"
}

tailscale_cmd() {
    cat <<EOF
# Tailscale (the bootstrap already installs it). Enrol by login URL: no key is created, stored or passed.
gcloud compute ssh $NAME --zone=$ZONE --project=$PROJECT
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --ssh --hostname=$NAME
EOF
}

body_fetch_key() {
    cat <<'EOF'
#!/bin/bash
set -euo pipefail
umask 077
dir="${RUNTIME_DIRECTORY:?}"
meta=http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token
tok="$(curl -fsS -H 'Metadata-Flavor: Google' "$meta" | jq -er .access_token)"
stage="$dir-staging"
install -d -m 0700 "$stage"
tmp="$(mktemp "$stage/.key.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
! id himmel > /dev/null 2>&1 || [ "$(id -u)" != 0 ] || chown himmel:himmel "$tmp"
printf 'header = "Authorization: Bearer %s"\n' "$tok" | curl -fsS --config - "https://secretmanager.googleapis.com/v1/projects/${WORKER_PROJECT:?}/secrets/${WORKER_SECRET_NAME:?}/versions/latest:access" | jq -er .payload.data | base64 -d > "$tmp"
[ -s "$tmp" ]
mv -fT "$tmp" "$dir/openrouter-key" # prim-ok: runs on the VM at boot, where scripts/lib/prim.sh is absent
EOF
}

body_run_loop() {
    cat <<'EOF'
#!/bin/bash
set -u
dir="${RUNTIME_DIRECTORY:?}"
while :; do
    : > "$dir/heartbeat"
    sleep 60 & wait $!
done
EOF
}

body_egress() {
    cat <<'EOF'
#!/bin/bash
set -euo pipefail
ips="$(getent ahostsv4 openrouter.ai | awk '$2 == "STREAM" { print $1 }' | sort -u)" || true
[ -n "$ips" ] || { echo "himmel-egress: openrouter.ai did not resolve, keeping the current rules" >&2; exit 1; }
iptables -C OUTPUT -d 169.254.169.254 -m owner --uid-owner himmel -j REJECT 2> /dev/null || iptables -A OUTPUT -d 169.254.169.254 -m owner --uid-owner himmel -j REJECT
iptables-restore --noflush << RULES
*filter
:HIMMEL_EGRESS - [0:0]
-A HIMMEL_EGRESS -o lo -j ACCEPT
-A HIMMEL_EGRESS -o tailscale0 -j ACCEPT
-A HIMMEL_EGRESS -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
$(for ip in $ips; do echo "-A HIMMEL_EGRESS -d $ip -p tcp --dport 443 -j ACCEPT"; done)
-A HIMMEL_EGRESS -j REJECT
COMMIT
RULES
iptables -C OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS 2> /dev/null || iptables -A OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS
ip6tables-restore --noflush << RULES
*filter
:HIMMEL_EGRESS6 - [0:0]
-A HIMMEL_EGRESS6 -o lo -j ACCEPT
-A HIMMEL_EGRESS6 -o tailscale0 -j ACCEPT
-A HIMMEL_EGRESS6 -j REJECT
COMMIT
RULES
ip6tables -C OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS6 2> /dev/null || ip6tables -A OUTPUT -m owner --uid-owner himmel -j HIMMEL_EGRESS6
EOF
}

body_idle_guard() {
    cat <<'EOF'
#!/bin/bash
set -u
: "${GUARD_UPTIME:=/proc/uptime}" "${GUARD_LOADAVG:=/proc/loadavg}" "${GUARD_STATE_DIR:=/run/himmel-worker-guard}"
: "${GUARD_BUSY_DIR:=/run/himmel-worker}" "${GUARD_POWEROFF:=systemctl poweroff}"
now="${GUARD_NOW:-$(date +%s)}"
off() {
    echo "himmel-worker-guard: $1, powering off" >&2
    # shellcheck disable=SC2086
    $GUARD_POWEROFF
    exit $?
}
read -r up _ < "$GUARD_UPTIME" # read-sink-ok: a root-run guard whose seam variables come from its own systemd unit, never from agent input
[ "${up%.*}" -lt $((${MAX_TTL_HOURS:?} * 3600)) ] || off "max TTL of ${MAX_TTL_HOURS}h reached"
busy=0
[ -z "$(who)" ] || busy=1
! pgrep -f '^tmux( |$)|^tmux: server' > /dev/null || busy=1
read -r load _ < "$GUARD_LOADAVG" # read-sink-ok: a root-run guard whose seam variables come from its own systemd unit, never from agent input
! awk -v l="$load" 'BEGIN { exit !(l >= 0.30) }' || busy=1
for m in "$GUARD_BUSY_DIR"/busy.*; do
    [ -e "$m" ] && [ -d "/proc/${m##*.}" ] && busy=1
done
mkdir -p "$GUARD_STATE_DIR"
idle="$GUARD_STATE_DIR/idle-since"
if [ "$busy" -eq 1 ]; then
    rm -f "$idle"
    exit 0
fi
[ -e "$idle" ] || echo "$now" > "$idle"
since="$(< "$idle")"
[ $((now - since)) -lt $((${IDLE_MINUTES:?} * 60)) ] || off "idle for ${IDLE_MINUTES}m"
EOF
}

body_proof_wrapper() {
    cat <<'EOF'
#!/bin/bash
set -euo pipefail
dir=/run/himmel-worker
key="$dir/openrouter-key"
[ $# -gt 0 ] || { echo "usage: himmel-proof CMD [ARGS...]" >&2; exit 2; }
[ -r "$key" ] || { echo "himmel-proof: $key is unreadable (run as the himmel user while himmel-proofing-worker.service is active)" >&2; exit 1; }
OPENROUTER_API_KEY="$(< "$key")"
export OPENROUTER_API_KEY
marker="$dir/busy.$$"
: > "$marker"
trap 'rm -f "$marker"' EXIT
"$@"
EOF
}

body_unit_worker() {
    cat <<'EOF'
[Unit]
Description=Himmel proofing worker (OpenRouter key from Secret Manager, tmpfs only)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=himmel
EnvironmentFile=/etc/himmel-worker/worker.env
RuntimeDirectory=himmel-worker
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=restart
ExecStartPre=+/usr/local/libexec/himmel-worker/himmel-egress.sh
ExecStartPre=+/usr/local/libexec/himmel-worker/fetch-key.sh
ExecStart=/usr/local/libexec/himmel-worker/run-worker.sh
Restart=on-failure
RestartSec=30
KillMode=process
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes

[Install]
WantedBy=multi-user.target
EOF
}

body_unit_refresh() {
    cat <<'EOF'
[Unit]
Description=Himmel worker key refresh and egress rules (root)

[Service]
Type=oneshot
User=root
EnvironmentFile=/etc/himmel-worker/worker.env
Environment=RUNTIME_DIRECTORY=/run/himmel-worker
ExecStart=-/usr/local/libexec/himmel-worker/fetch-key.sh
ExecStart=/usr/local/libexec/himmel-worker/himmel-egress.sh
EOF
}

body_timer_refresh() {
    cat <<'EOF'
[Unit]
Description=Himmel worker key refresh and egress rules, every 30 minutes

[Timer]
OnBootSec=5min
OnUnitActiveSec=30min

[Install]
WantedBy=timers.target
EOF
}

body_unit_guard() {
    cat <<'EOF'
[Unit]
Description=Himmel worker idle and max-TTL guard

[Service]
Type=oneshot
EnvironmentFile=/etc/himmel-worker/worker.env
ExecStart=/usr/local/libexec/himmel-worker/idle-guard.sh
EOF
}

body_timer_guard() {
    cat <<'EOF'
[Unit]
Description=Himmel worker idle and max-TTL guard, every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF
}

body_apparmor_bwrap() {
    cat <<'EOF'
abi <abi/4.0>,
include <tunables/global>
profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
}
EOF
}

emit_file() {
    printf "cat > %s <<'HIMMEL_EOF'\n" "$1"
    "$2"
    printf 'HIMMEL_EOF\nchmod %s %s\n' "$3" "$1"
}

render_bootstrap() {
    cat <<'EOF'
#!/bin/bash
set -euo pipefail
install -d -m 0755 /usr/local/libexec/himmel-worker /etc/himmel-worker
EOF
    printf "cat > /etc/himmel-worker/worker.env <<'HIMMEL_EOF'\nWORKER_PROJECT=%s\nWORKER_SECRET_NAME=%s\nIDLE_MINUTES=%s\nMAX_TTL_HOURS=%s\nHIMMEL_EOF\n" "$PROJECT" "$SECRET" "$IDLE" "$TTL"
    emit_file /usr/local/libexec/himmel-worker/idle-guard.sh body_idle_guard 0755
    emit_file /etc/systemd/system/himmel-worker-guard.service body_unit_guard 0644
    emit_file /etc/systemd/system/himmel-worker-guard.timer body_timer_guard 0644
    cat <<'EOF'
systemctl daemon-reload
systemctl enable --now himmel-worker-guard.timer # t13b-ok: the spend guard arms first, before any fallible install step, on the GCP worker VM only
EOF
    cat <<EOF
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq iptables git curl jq tmux shellcheck python3 python3-pip unzip ca-certificates bubblewrap gh rsync socat zstd xz-utils build-essential dbus-user-session
id himmel > /dev/null 2>&1 || useradd --create-home --shell /bin/bash himmel
if [ ! -x /usr/local/bin/bun ]; then
    bun_dir="\$(mktemp -d -t himmel-bun.XXXXXX)" # prim-ok: runs on the VM at boot, where scripts/lib/prim.sh is absent
    curl -fsSL -o "\$bun_dir/bun.zip" https://github.com/oven-sh/bun/releases/download/bun-v$BUN_VERSION/bun-linux-x64.zip
    echo "$BUN_SHA256  \$bun_dir/bun.zip" | sha256sum -c -
    unzip -q -o -d "\$bun_dir/x" "\$bun_dir/bun.zip"
    install -m 755 "\$bun_dir/x/bun-linux-x64/bun" /usr/local/bin/bun
    rm -rf "\$bun_dir"
fi
ln -sfn bun /usr/local/bin/bunx
if [ "\$(/usr/local/bin/node --version 2> /dev/null)" != v$NODE_VERSION ] || ! /usr/local/bin/node /usr/local/bin/npm --version > /dev/null 2>&1; then
    node_dir="\$(mktemp -d -t himmel-node.XXXXXX)" # prim-ok: runs on the VM at boot, where scripts/lib/prim.sh is absent
    curl -fsSL -o "\$node_dir/node.tar.xz" https://nodejs.org/dist/v$NODE_VERSION/node-v$NODE_VERSION-linux-x64.tar.xz
    echo "$NODE_TARBALL_SHA256  \$node_dir/node.tar.xz" | sha256sum -c -
    rm -rf /usr/local/lib/node_modules/npm
    tar -xJf "\$node_dir/node.tar.xz" -C /usr/local --strip-components=1 --no-same-owner --exclude='*/README.md' --exclude='*/LICENSE' --exclude='*/CHANGELOG.md'
    rm -rf "\$node_dir"
fi
if ! echo "$CLAUDE_LINUX_X64_SHA256  /usr/local/bin/claude" | sha256sum -c --status - 2> /dev/null; then
    claude_dir="\$(mktemp -d -t himmel-claude.XXXXXX)" # prim-ok: runs on the VM at boot, where scripts/lib/prim.sh is absent
    curl -fsSL -o "\$claude_dir/claude" https://downloads.claude.ai/claude-code-releases/$CLAUDE_VERSION/linux-x64/claude
    echo "$CLAUDE_LINUX_X64_SHA256  \$claude_dir/claude" | sha256sum -c -
    install -m 755 "\$claude_dir/claude" /usr/local/bin/claude
    rm -rf "\$claude_dir"
fi
command -v tailscale > /dev/null 2>&1 || curl -fsSL https://tailscale.com/install.sh | sh
EOF
    emit_file /etc/apparmor.d/bwrap body_apparmor_bwrap 0644
    echo 'apparmor_parser -r /etc/apparmor.d/bwrap'
    if [ -n "$REPO_URL" ]; then
        printf "[ -d ~himmel/himmel/.git ] || runuser -u himmel -- git clone --branch '%s' '%s' ~himmel/himmel\n" "$REPO_REF" "$REPO_URL"
    fi
    emit_file /usr/local/libexec/himmel-worker/fetch-key.sh body_fetch_key 0755
    emit_file /usr/local/libexec/himmel-worker/run-worker.sh body_run_loop 0755
    emit_file /usr/local/bin/himmel-proof body_proof_wrapper 0755
    emit_file /etc/systemd/system/himmel-proofing-worker.service body_unit_worker 0644
    emit_file /usr/local/libexec/himmel-worker/himmel-egress.sh body_egress 0755
    emit_file /etc/systemd/system/himmel-worker-refresh.service body_unit_refresh 0644
    emit_file /etc/systemd/system/himmel-worker-refresh.timer body_timer_refresh 0644
    cat <<'EOF'
systemctl daemon-reload
systemctl enable himmel-proofing-worker.service # t13b-ok: operator-armed on the GCP worker VM only, never on a station
systemctl restart himmel-proofing-worker.service
EOF
    cat <<'EOF'
systemctl enable --now himmel-worker-refresh.timer # t13b-ok: operator-armed on the GCP worker VM only, never on a station
/usr/local/libexec/himmel-worker/himmel-egress.sh
EOF
}

show_bootstrap() {
    printf '\n### startup-script (metadata-from-file; holds the secret NAME only, never a value)\n'
    printf '%s\n' "$1"
    printf '### end startup-script\n\n'
    tailscale_cmd
}

retry_sa() {
    if [ "$DRY" -eq 1 ]; then run "$@"; return; fi
    local i o max="${GCP_WORKER_SA_RETRIES:-12}" pause="${GCP_WORKER_SA_SLEEP:-5}"
    local why
    for ((i = 1; ; i++)); do
        o="$("$GCLOUD" "$@" 2>&1)" && { printf '%s\n' "$o"; return 0; }
        printf '%s\n' "$o" >&2
        if grep -Eq "of type 'serviceAccount' was not found|Service account [^ ]+ does not exist" <<< "$o"; then
            why="the service account has not propagated yet"
        elif [ "$1" = secrets ] && grep -Eq 'HTTPError 409|ABORTED|concurrent policy changes' <<< "$o"; then
            why="another launch changed the secret's policy"
        else
            return 1
        fi
        [ "$i" -le "$max" ] || return 1
        echo "gcp-worker: $why; retry $i of $max in ${pause}s" >&2
        sleep "$pause"
    done
}

bind_secret() {
    retry_sa secrets add-iam-policy-binding "$SECRET" --project="$PROJECT" --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor
}

create_sa() {
    local own=()
    [ -z "$RUN_TOKEN" ] || own=(--description="himmel-run=$RUN_TOKEN")
    run iam service-accounts create "$SA_ID" --project="$PROJECT" --display-name=himmel-proofing-worker ${own[@]+"${own[@]}"}
}

create_vm() {
    local labels=himmel-worker=proofing extra=()
    [ -z "$RUN_TOKEN" ] || labels="$labels,himmel-run=$RUN_TOKEN"
    [ "$NESTED" -eq 0 ] || extra=(--enable-nested-virtualization --max-run-duration=12h --instance-termination-action=DELETE)
    retry_sa compute instances create "$NAME" --project="$PROJECT" --zone="$ZONE" --machine-type="$MACHINE" \
        --image-family=ubuntu-2404-lts-amd64 --image-project=ubuntu-os-cloud \
        --boot-disk-size="${DISK_GB}GB" --boot-disk-type=pd-balanced \
        --service-account="$SA" --scopes=https://www.googleapis.com/auth/cloud-platform \
        --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
        --labels="$labels" ${extra[@]+"${extra[@]}"} \
        --metadata=enable-oslogin=TRUE \
        --metadata-from-file="startup-script=$1"
}

require_worker_label() {
    exists compute instances describe "$NAME" --project="$PROJECT" --zone="$ZONE" --format='value(labels)' || return 0
    grep -Eq '(^|;)himmel-worker=proofing(;|$)' <<< "$LOOKUP" || die "$NAME exists but is not a himmel proofing worker (no himmel-worker=proofing label); refusing to touch it"
}

cmd_up() {
    local boot tmpd status vm_found
    boot="$(render_bootstrap)" || die "render failed"
    assert_clean "$boot" "startup script"
    if [ "$DRY" -eq 1 ]; then
        create_sa
        bind_secret
        create_vm startup-script.sh
        show_bootstrap "$boot"
        return 0
    fi
    exists secrets describe "$SECRET" --project="$PROJECT" --format='value(name)' \
        || die "secret '$SECRET' does not exist; create it once with: gcloud secrets create $SECRET --project=$PROJECT --replication-policy=automatic, then add the key from a file or stdin: gcloud secrets versions add $SECRET --project=$PROJECT --data-file=-"
    vm_found=0
    if exists compute instances describe "$NAME" --project="$PROJECT" --zone="$ZONE" --format='value(status)'; then
        vm_found=1
        status="$LOOKUP"
        require_worker_label
        [ -z "$RUN_TOKEN" ] || die "existing instance: --run-token needs a fresh VM, run down first" 2
        if [ "$NESTED" -eq 1 ]; then
            exists compute instances describe "$NAME" --project="$PROJECT" --zone="$ZONE" --format='value(advancedMachineFeatures.enableNestedVirtualization)' \
                && [ "$LOOKUP" = True ] || die "existing instance has no nested virtualization: run down first" 2
        fi
    fi
    if [ -n "$RUN_TOKEN" ]; then
        create_sa || die "service account create failed"
    else
        exists iam service-accounts describe "$SA" --project="$PROJECT" --format='value(email)' \
            || create_sa || die "service account create failed"
    fi
    bind_secret || die "secret binding failed"
    # shellcheck source=../lib/prim.sh
    . "$HERE/../lib/prim.sh" || die "cannot load scripts/lib/prim.sh"
    tmpd="$(tmpdir)" || die "mktemp failed"
    # shellcheck disable=SC2064  # expand now: tmpd is local and gone when the trap fires
    trap "rm -rf '$tmpd'" EXIT
    chmod 700 "$tmpd"
    printf '%s\n' "$boot" > "$tmpd/startup-script.sh" || die "cannot write the startup script"
    if [ "$vm_found" -eq 1 ]; then
        run compute instances add-metadata "$NAME" --project="$PROJECT" --zone="$ZONE" --metadata-from-file="startup-script=$tmpd/startup-script.sh" || die "could not refresh the startup script"
        case "$status" in
            RUNNING) echo "gcp-worker: $NAME is already running; the refreshed secret name and limits apply at its next boot (stop, then up)" ;;
            TERMINATED|STOPPED) run compute instances start "$NAME" --project="$PROJECT" --zone="$ZONE" || die "start failed" ;;
            SUSPENDED) run compute instances resume "$NAME" --project="$PROJECT" --zone="$ZONE" || die "resume failed" ;;
            *) echo "gcp-worker: $NAME is $status; check 'status' in a minute" ;;
        esac
    else
        create_vm "$tmpd/startup-script.sh" || die "instances create failed"
    fi
    tailscale_cmd
}

cmd_status() {
    local rc=0
    run compute instances describe "$NAME" --project="$PROJECT" --zone="$ZONE" --format='table(name,status,zone.basename(),networkInterfaces[0].accessConfigs[0].natIP)' || rc=1
    run secrets get-iam-policy "$SECRET" --project="$PROJECT" || rc=1
    return "$rc"
}

cmd_stop() {
    [ "$DRY" -eq 1 ] || require_worker_label
    run compute instances stop "$NAME" --project="$PROJECT" --zone="$ZONE"
}

cmd_down() {
    local rc=0
    [ "$DRY" -eq 1 ] || require_worker_label
    run_tolerant compute instances delete "$NAME" --project="$PROJECT" --zone="$ZONE" --quiet || die "could not delete $NAME; the secret binding and service account are left in place so the VM can still read its key"
    run_tolerant secrets remove-iam-policy-binding "$SECRET" --project="$PROJECT" --member="serviceAccount:$SA" --role=roles/secretmanager.secretAccessor || rc=1
    run_tolerant iam service-accounts delete "$SA" --project="$PROJECT" --quiet || rc=1
    return "$rc"
}

guard_inputs "$@"
parse "$@"
validate
if [ "$TS_ONLY" -eq 1 ]; then tailscale_cmd; exit 0; fi
[ -n "$cmd" ] || die "usage: gcp-worker.sh [--dry-run] [flags] up|status|stop|down | --print-tailscale-cmd" 2
"cmd_$cmd"

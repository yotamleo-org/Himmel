#!/usr/bin/env bash
# gcp-runner-startup.sh -- the GCE startup script of one ephemeral CI runner VM.
# gcp-runners.sh up hands it to the VM as metadata; it runs once
# as root at boot: install the tools ci.yml's github-hosted-gated steps would
# install, start ONE just-in-time (always ephemeral) runner labelled gcp from the
# per-VM `jit-config` metadata, run one job as the non-root, sudo-less `runner`
# user behind the root-owned fork guard (`job-started-hook`, wired as
# ACTIONS_RUNNER_HOOK_JOB_STARTED), then power off. The VM holds no PAT, no
# registration token and no shared secret: the JIT config is good for this one runner.
# The subnet denies all egress but tcp:3128 to the squid proxy, so the `proxy-env`
# metadata (gcp-net.sh proxy-env) is exported for apt and inherited by run.sh; no runner-writable .env
# exists, the hook, repo and XDG_RUNTIME_DIR ride on the runuser line. The JIT config reaches run.sh
# through ACTIONS_RUNNER_INPUT_JITCONFIG, never argv, and an iptables owner-match rule blocks metadata.
#
# The runner tarball is a pinned version, verified against its pinned sha256 before it is
# extracted (bump both together from the release notes' BEGIN SHA linux-x64 line).
set -uo pipefail

RUNNER_VERSION=2.338.2
RUNNER_SHA256=baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40

md() { curl -fsS -H 'Metadata-Flavor: Google' "http://metadata.google.internal/computeMetadata/v1/instance/attributes/$1"; }

trap 'poweroff' EXIT

export DEBIAN_FRONTEND=noninteractive
proxy_env="$(md proxy-env)" || exit 1
while IFS='=' read -r k v; do
    case "$k" in HTTPS_PROXY|HTTP_PROXY|NO_PROXY|https_proxy|http_proxy|no_proxy) export "$k=$v" ;; esac
done <<< "$proxy_env"
# shellcheck disable=SC2154  # exported by the loop above
printf 'Acquire::http::Proxy "%s";\nAcquire::https::Proxy "%s";\n' "$http_proxy" "$https_proxy" > /etc/apt/apt.conf.d/95ci-proxy
apt-get update -qq || exit 1
apt-get install -y -qq iptables at bubblewrap socat ffmpeg git jq curl unzip shellcheck python3-pip nodejs npm zsh fish || exit 1
systemctl enable --now atd  # t13b-ok: stock at daemon on a throwaway CI VM, not a himmel service
systemctl is-active --quiet atd || exit 1
sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 || true
python3 -m pip install --break-system-packages --ignore-installed --disable-pip-version-check pre-commit==4.7.0 || exit 1

id runner >/dev/null 2>&1 || useradd --create-home --shell /bin/bash runner
BUN_VERSION=1.4.5
BUN_SHA256=94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb
bun_dir="$(mktemp -d -t bun.XXXXXX)" || exit 1  # prim-ok: the VM startup script runs at boot before any checkout exists, so scripts/lib/prim.sh is absent
bun_zip="$bun_dir/bun-linux-x64.zip"
curl -fsSL -o "$bun_zip" "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64.zip" || exit 1
echo "${BUN_SHA256}  ${bun_zip}" | sha256sum -c - || exit 1
unzip -q -o -d "$bun_dir/x64" "$bun_zip" || exit 1
install -D -m 755 -o runner -g runner "$bun_dir/x64/bun-linux-x64/bun" /home/runner/.bun/bin/bun || exit 1
chown -R runner:runner /home/runner/.bun
md check25-tools > /root/check25-tools.sh || exit 1
bash /root/check25-tools.sh --verify || echo "gcp-runner-startup: image not baked with the current Check 25 tools (gcp-image.sh bake), starting the runner without them" >&2
rm -f /root/check25-tools.sh
rm -rf "$bun_dir"
mkdir -p /opt/runner
tarball="/opt/runner/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz"
curl -fsSL -o "$tarball" "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz" || exit 1
echo "${RUNNER_SHA256}  ${tarball}" | sha256sum -c - || exit 1
tar -xz -C /opt/runner -f "$tarball" || exit 1
rm -f "$tarball"
/opt/runner/bin/installdependencies.sh || exit 1
chown -R runner:runner /opt/runner

jit="$(md jit-config)" || exit 1
repo="$(md runner-repo)" || exit 1
install -d -m 755 -o root -g root /usr/local/lib/himmel
md job-started-hook > /usr/local/lib/himmel/job-started-hook.sh || exit 1
[ -s /usr/local/lib/himmel/job-started-hook.sh ] || exit 1
chown root:root /usr/local/lib/himmel/job-started-hook.sh || exit 1
chmod 755 /usr/local/lib/himmel/job-started-hook.sh || exit 1
rm -f /opt/runner/.env
iptables -A OUTPUT -d 169.254.169.254 -m owner --uid-owner runner -j REJECT || exit 1
loginctl enable-linger runner || exit 1
runner_uid="$(id -u runner)" || exit 1
systemctl start "user@${runner_uid}.service" || exit 1
for _ in $(seq 1 30); do [ -d "/run/user/${runner_uid}" ] && break; sleep 1; done
[ -d "/run/user/${runner_uid}" ] || exit 1
export ACTIONS_RUNNER_INPUT_JITCONFIG="$jit" HOME=/home/runner USER=runner
runuser -u runner -- env XDG_RUNTIME_DIR="/run/user/${runner_uid}" \
    ACTIONS_RUNNER_HOOK_JOB_STARTED=/usr/local/lib/himmel/job-started-hook.sh HIMMEL_CI_RUNNER_REPO="$repo" \
    bash -c 'cd /opt/runner && exec ./run.sh'

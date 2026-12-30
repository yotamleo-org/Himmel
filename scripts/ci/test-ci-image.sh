#!/usr/bin/env bash
# scripts/ci/test-ci-image.sh -- the prebuilt CI image carries every
# tool ci.yml and gcp-runner-startup.sh install today, at the SAME pins, and its
# build workflow pushes to GHCR only when the Dockerfile changes.
#
# The expected package list and pins are read live from ci.yml, .bun-version and
# gcp-runner-startup.sh (the real environment), never retyped here, so a bump in
# one place that skips the Dockerfile fails this suite. Pure text assertions; no
# docker, no network.
#
# Usage: bash scripts/ci/test-ci-image.sh
# Exit codes: 0 -- all rows pass; 1 -- at least one fails.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CI_YML="${CI_YML:-$ROOT/.github/workflows/ci.yml}"
STARTUP="${STARTUP:-$ROOT/scripts/ci/gcp-runner-startup.sh}"
DOCKERFILE="${DOCKERFILE:-$ROOT/.github/ci-image/Dockerfile}"
WORKFLOW="${WORKFLOW:-$ROOT/.github/workflows/ci-image.yml}"
fails=0
ok()  { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

if [ ! -f "$DOCKERFILE" ]; then
  bad "Dockerfile missing: ${DOCKERFILE#"$ROOT"/}"
  echo "$fails failed" >&2
  exit 1
fi
dockerfile_text() { sed -e '/^[[:space:]]*#/d' -e 's/[[:space:]]#.*$//'; }
df_text="$(dockerfile_text < "$DOCKERFILE")"
apt_stanza() { awk '/apt-get install/ {f=1} f {print} f && !/\\$/ {exit}'; }
apt_text="$(apt_stanza <<< "$df_text")"
has() {
  local esc
  esc="$(printf '%s' "$1" | sed 's/[][\.*^$/]/\\&/g')"
  grep -Eq -- "(^|[[:space:]])${esc}([[:space:]\\\\=]|\$)" <<< "${2:-$df_text}"
}

apt_install_pkgs() {
  grep -E '^ +(- )?(run: )?bash \.github/scripts/apt-install\.sh ' \
    | sed -E "s/[[:space:]]#.*$//; s/^.*bash \.github\/scripts\/apt-install\.sh //; s/'//g" | tr ' ' '\n' | sed -E 's/=.*//' | grep -v '^$' | sort -u
}
ci_pkgs="$(apt_install_pkgs < "$CI_YML")"
[ -n "$ci_pkgs" ] || bad "no apt-install.sh packages found in ci.yml (parse failure)"
for p in $ci_pkgs; do
  if has "$p" "$apt_text"; then ok "Dockerfile installs ci.yml apt package $p"
  else bad "Dockerfile lacks ci.yml apt package $p"; fi
done

gcp_pkgs="$(grep -E '^apt-get install ' "$STARTUP" | sed -E 's/^apt-get install -y -qq //; s/ \|\|.*//' | tr ' ' '\n' | grep -vxE 'iptables|nodejs|npm' | sort -u)"
[ -n "$gcp_pkgs" ] || bad "no apt-get install list found in gcp-runner-startup.sh (parse failure)"
for p in $gcp_pkgs; do
  if has "$p" "$apt_text"; then ok "Dockerfile installs gcp-runner apt package $p"
  else bad "Dockerfile lacks gcp-runner apt package $p"; fi
done

ff_pin="$(grep -oE "ffmpeg=[^' ]+" "$CI_YML")"
ff_pin="${ff_pin%%$'\n'*}"
if [ -n "$ff_pin" ] && has "$ff_pin" "$apt_text"; then ok "Dockerfile carries ci.yml's ffmpeg pin $ff_pin"
else bad "Dockerfile lacks ci.yml's ffmpeg pin (${ff_pin:-none found})"; fi

bun_ver="$(tr -d '[:space:]' < "$ROOT/.bun-version")"
if has "BUN_VERSION=${bun_ver}"; then ok "Dockerfile pins bun $bun_ver (.bun-version)"
else bad "Dockerfile does not pin BUN_VERSION=$bun_ver"; fi

pc_pin="$(grep -oE '^pre-commit==[0-9.]+' "$ROOT/.github/ci-image/requirements-ci.txt")"
pc_pin="${pc_pin%%$'\n'*}"
if [ -n "$pc_pin" ] && grep -qF -- '--require-hashes' <<< "$df_text" && grep -qF -- '-r /tmp/requirements-ci.txt' <<< "$df_text" \
  && grep -qF -- '--require-hashes --only-binary=:all: -r .github/ci-image/requirements-ci.txt' "$CI_YML"; then
  ok "Dockerfile and ci.yml install $pc_pin from the hashed requirements-ci.txt"
else bad "Dockerfile and ci.yml do not both install the hashed requirements-ci.txt (${pc_pin:-no pre-commit pin in it})"; fi
node_major="$(grep -oE "node-version: '[0-9]+" "$CI_YML")"
node_major="${node_major%%$'\n'*}"
node_major="${node_major##*\'}"
node_ver="$(sed -n 's/^ARG NODE_VERSION=//p' <<< "$df_text")"
if [ -n "$node_major" ] && [ "${node_ver%%.*}" = "$node_major" ] && grep -Eq '^ARG NODE_SHA256=[0-9a-f]{64}$' <<< "$df_text"; then
  ok "Dockerfile pins node $node_ver (major $node_major) with a sha256"
else bad "Dockerfile does not pin a node ${node_major:-?}.x NODE_VERSION with NODE_SHA256 (found ${node_ver:-none})"; fi

node_min="$(printf '%s\n' 22.23.4 "$node_ver" | sort -V)"
if [ "${node_min%%$'\n'*}" = "22.23.4" ]; then ok "Dockerfile node $node_ver is at or above the patched 22.23.4"
else bad "Dockerfile node ${node_ver:-none} is below the patched 22.23.4"; fi

wf_dir="$(dirname "$WORKFLOW")"
loose="$(grep -hoE "(node-version: |\|\| |node: )'[0-9]+'" "$wf_dir/ci.yml" "$wf_dir/config-ui-e2e.yml" "$wf_dir/pages.yml" "$wf_dir/release.yml" | wc -l)"
if [ "$loose" -eq 0 ]; then ok "every setup-node node-version pins an exact patch"
else bad "$loose setup-node node-version value(s) pin only a major"; fi

if grep -Eq '^FROM [^[:space:]@]+@sha256:[0-9a-f]{64}$' <<< "$df_text"; then ok "Dockerfile FROM is pinned by @sha256: digest"
else bad "Dockerfile FROM is not pinned by @sha256: digest"; fi

gl_ver="$(grep -oE '^ +ver=[0-9.]+' "$CI_YML")"
gl_ver="${gl_ver%%$'\n'*}"
gl_ver="${gl_ver##*=}"
gl_sha="$(grep -oE '^ +sha=[0-9a-f]{64}' "$CI_YML")"
gl_sha="${gl_sha%%$'\n'*}"
gl_sha="${gl_sha##*=}"
if [ -n "$gl_ver" ] && [ -n "$gl_sha" ] && has "GITLEAKS_VERSION=${gl_ver}" && has "GITLEAKS_SHA256=${gl_sha}"; then
  ok "Dockerfile pins gitleaks $gl_ver with ci.yml's sha256"
else bad "Dockerfile does not pin gitleaks ${gl_ver:-?} / ${gl_sha:-?}"; fi

sc_rev="$(awk '/repo:.*shellcheck-py/ {f=1; next} f && /rev:/ {sub(/^.*rev:[ ]*v?/, ""); print; exit}' "$ROOT/.pre-commit-config.yaml")"
sc_req="$(sed -n 's/^shellcheck-py==\([0-9.]*\).*/\1/p' "$ROOT/.github/ci-image/requirements-shellcheck.txt")"
sc_req="${sc_req%%$'\n'*}"
if [ -n "$sc_rev" ] && [ "$sc_req" = "$sc_rev" ] && grep -qF -- '-r /tmp/requirements-shellcheck.txt' <<< "$df_text"; then
  ok "Dockerfile installs shellcheck-py $sc_rev from the hashed requirements-shellcheck.txt"
else bad "Dockerfile does not install shellcheck-py==${sc_rev:-?} from requirements-shellcheck.txt (file pins ${sc_req:-none})"; fi

ruff_req="$(grep -oE '^ruff==[0-9.]+' "$ROOT/.github/ci-image/requirements-ruff.txt" 2>/dev/null)"
ruff_hashes="$(grep -cE -- '--hash=sha256:[0-9a-f]{64}' "$ROOT/.github/ci-image/requirements-ruff.txt" 2>/dev/null)"
if [ -n "$ruff_req" ] && [ "${ruff_hashes:-0}" -gt 0 ] && grep -qE -- '-r [^ ]*requirements-ruff\.txt' <<< "$df_text"; then
  ok "Dockerfile installs $ruff_req from the hashed requirements-ruff.txt"
else bad "Dockerfile does not install ruff from requirements-ruff.txt (file pins ${ruff_req:-none})"; fi

shard_setup="$(awk '
  /^  [a-z][a-z0-9-]*:/ { shard = ($1 == "shell-unit-shard:") }
  shard && /- run: bash scripts\/ci\/home-canary.sh/ { exit }
  shard && !/^[[:space:]]*#/ { print }
' "$CI_YML")"
sc_step="$(awk '
  /^      - name: pinned shellcheck for shell-unit/ { step = 1; next }
  step && /^      - / { exit }
  step { print }
' <<< "$shard_setup")"
if [ -n "$sc_req" ] && [ "$sc_req" = "$sc_rev" ] \
  && grep -qxF "        if: runner.environment == 'github-hosted' && !job.container.id" <<< "$sc_step" \
  && grep -qxF "          python -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: --target \"\$RUNNER_TEMP/shellcheck-pinned\" -r .github/ci-image/requirements-shellcheck.txt" <<< "$sc_step" \
  && grep -qxF "          echo \"\$RUNNER_TEMP/shellcheck-pinned/bin\" >> \"\$GITHUB_PATH\"" <<< "$sc_step"; then
  ok "host shell-unit shards install the image shellcheck-py $sc_req on PATH before suites"
else bad "host shell-unit shards do not install the image shellcheck-py ${sc_req:-none} on PATH before suites"; fi

fx_pkgs="$(apt_install_pkgs <<< "        run: bash .github/scripts/apt-install.sh fixture-pkg socat")"
if grep -qx fixture-pkg <<< "$fx_pkgs"; then
  ok "parser reads a single-line run: apt-install.sh call"
else bad "parser misses a single-line run: apt-install.sh call"; fi
fx_df="$(printf '%s\n' 'FROM scratch' '# ARG BUN_VERSION=9.9.9' "RUN apt-get install -y \\" '      git # fixture-pkg')"
if has "BUN_VERSION=9.9.9" "$(dockerfile_text <<< "$fx_df")"; then bad "a pin written only in a Dockerfile comment satisfies has()"
else ok "a pin written only in a Dockerfile comment does not count"; fi
if has fixture-pkg "$(apt_stanza <<< "$(dockerfile_text <<< "$fx_df")")"; then bad "a package named only in an apt-install comment satisfies has()"
else ok "a package named only in an apt-install comment does not count"; fi

if [ ! -f "$WORKFLOW" ]; then
  bad "build workflow missing: ${WORKFLOW#"$ROOT"/}"
else
  wf="$(grep -v '^ *#' "$WORKFLOW")"
  wfrow() {
    local desc="$1" pat
    shift
    for pat in "$@"; do
      if ! grep -Eq -- "$pat" <<< "$wf"; then bad "workflow: $desc"; return; fi
    done
    ok "workflow: $desc"
  }
  wfrow "builds on push to main when .github/ci-image/** changes" '^    paths:' '\.github/ci-image/\*\*' 'branches: \[main\]'
  wfrow "has a weekly schedule" '^  schedule:' 'cron:'
  wfrow "has workflow_dispatch" 'workflow_dispatch'
  wfrow "tags :<sha> and :latest" 'IMAGE: ghcr\.io/[$][{][{] *github\.repository_owner *[}][}]/himmel-ci( #.*)?$' '[$]IMAGE:[$][{][{] *github\.sha *[}][}]' '[$]IMAGE:latest'
  wfrow "IMAGE line carries env-literal-ok so the base copy of the env-value lint accepts it" 'IMAGE: ghcr\.io/.* # env-literal-ok: [^ ]'
  wfrow "permissions are contents:read, with packages:write on the pushing job only" '^  contents: read' '^      packages: write'
  if grep -q '^  packages: write' <<< "$wf"; then bad "workflow grants packages:write at the workflow level"
  else ok "workflow grants packages:write at the job level only"; fi
  wfrow "job runs only on main of the real repo" "^    if: .*github\.repository == 'yotamleo-org/Himmel'.*github\.ref == 'refs/heads/main'"
  wfrow "job has timeout-minutes" 'timeout-minutes:'
  if grep -q 'pull_request' <<< "$wf"; then bad "workflow must not trigger on pull_request (no push from a fork PR)"
  else ok "workflow does not trigger on pull_request"; fi
fi

for p in bison gcc libc6-dev cron zsh python-is-python3 python3-yaml; do
  if has "$p" "$apt_text"; then ok "Dockerfile installs suite tool package $p"
  else bad "Dockerfile lacks suite tool package $p"; fi
done
if has 'zsh=5.9-*' "$apt_text"; then ok "Dockerfile pins zsh 5.9"
else bad "Dockerfile does not pin zsh=5.9-*"; fi
if grep -Eq '^ARG JQ_VERSION=(1\.([89]|[1-9][0-9])|[2-9]|[1-9][0-9]+)(\.[0-9]+)*$' <<< "$df_text"; then
  ok "Dockerfile pins jq 1.8 or later"
else bad "Dockerfile pins no jq 1.8 or later (the bash-ast jq programs do not compile on 1.7)"; fi
if grep -Fq "jq -n '{a: [1] + [2]}'" <<< "$df_text"; then ok "Dockerfile build compiles a bare binary-expression object value with jq"
else bad "Dockerfile build does not check that jq compiles {a: [1] + [2]}"; fi
want_sha="$(sed -n 's/^BASH32_SHA256=//p' "$ROOT/scripts/ci/check-bash32-parse.sh")"
if [ -n "$want_sha" ] && grep -qx "ARG BASH32_SHA256=$want_sha" <<< "$df_text"; then
  ok "the image's bash 3.2 source hash is check-bash32-parse.sh's"
else
  bad "Dockerfile BASH32_SHA256 does not match check-bash32-parse.sh"
fi
tgz=/usr/local/share/himmel-ci/bash-3.2.57.tar.gz
if grep -qF "tgz=$tgz" <<< "$df_text" && grep -qF -- "-o \"\$tgz\" https://" <<< "$df_text" \
  && grep -qF "echo \"\${BASH32_SHA256}  \$tgz\" | sha256sum -c -" <<< "$df_text" \
  && grep -qF "tarball=$tgz" "$CI_YML" && grep -qF "cp \"\$tarball\" \"\$RUNNER_TEMP/bash32/\"" "$CI_YML"; then
  ok "the image fetches and checks the bash 3.2 source, and ci.yml copies it from that path"
else
  bad "the bash 3.2 source in the image and ci.yml's copy of it do not agree"
fi
for v in SHFMT UV JQ; do
  if grep -Eq "^ARG ${v}_VERSION=[0-9.]+$" <<< "$df_text" && grep -Eq "^ARG ${v}_SHA256=[0-9a-f]{64}$" <<< "$df_text"; then
    ok "Dockerfile pins ${v}_VERSION with a sha256"
  else bad "Dockerfile does not pin ${v}_VERSION with ${v}_SHA256"; fi
  if grep -Eq "curl -fsSL -o [^ ]+ \"https://github\.com/[^\"]*[$][{]${v}_VERSION[}]" <<< "$df_text"; then
    ok "Dockerfile downloads the pinned ${v}_VERSION from github.com"
  else bad "Dockerfile does not download the pinned ${v}_VERSION from github.com"; fi
  if grep -Eq "echo \"[$][{]${v}_SHA256[}]  [^\"]+\" [|] sha256sum -c -" <<< "$df_text"; then
    ok "Dockerfile checks ${v}_SHA256 with sha256sum -c"
  else bad "Dockerfile does not check ${v}_SHA256 with sha256sum -c"; fi
done
if grep -Eq 'tar -x[a-z]*f [^ ]*/uv\.tgz.*--no-same-owner|--no-same-owner.*tar -x[a-z]*f [^ ]*/uv\.tgz' <<< "$df_text"; then
  ok "Dockerfile untars uv with --no-same-owner"
else bad "Dockerfile untars uv keeping the archive owner (no --no-same-owner)"; fi
smoke="$(grep -oE 'for t in [^;]+' "$WORKFLOW" 2>/dev/null)"
smoke="${smoke%%$'\n'*}"
for t in bison gcc crontab shfmt uv zsh python; do
  if has "$t" "$smoke"; then ok "workflow smoke-checks $t"
  else bad "workflow smoke list lacks $t"; fi
done
if awk '!/^ *#/ && index($0, "python -c \"import yaml\"") {found=1} END {exit !found}' "$WORKFLOW" 2>/dev/null; then ok "workflow smoke-checks the PyYAML import"
else bad "workflow does not smoke-check import yaml"; fi

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failed" >&2
exit 1

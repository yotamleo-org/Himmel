# .github/ci-image/Dockerfile -- the CI tooling image.
# Built and pushed to ghcr.io/<owner>/himmel-ci by .github/workflows/ci-image.yml
# when this directory changes (plus a weekly rebuild that refreshes the apt packages).
# Every pin below mirrors ci.yml / .bun-version / .pre-commit-config.yaml;
# scripts/ci/test-ci-image.sh fails when one drifts.
# The base is pinned by digest; Dependabot's docker entry bumps it.
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

ARG DEBIAN_FRONTEND=noninteractive
ARG NODE_VERSION=26.15.1
ARG NODE_SHA256=382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae
ARG BUN_VERSION=1.5.0
ARG BUN_SHA256=a88270d43012c3dd0bf41f1977af753851c383b179c889ae1dba822c43533b8e
ARG GITLEAKS_VERSION=8.30.1
ARG GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
ARG SHFMT_VERSION=3.15.0
ARG SHFMT_SHA256=f2492d84c0608cccadabf7b1f94f0b669352f17c5d19ecac5f1418b6835f5e41
ARG UV_VERSION=0.14.0
ARG UV_SHA256=5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9
ARG BASH32_SHA256=3fa9daf85ebf35068f090ce51283ddeeb3c75eb5bc70b1a4a7cb05868bfe06a4
ARG JQ_VERSION=1.8.2
ARG JQ_SHA256=b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f

# at/bubblewrap/socat: arm-resume + sandbox suites; ffmpeg 6.1: obsidian-triage HLS
# suite; sudo: ci.yml steps call it; gh: the ticket asks for it. The second line is
# the base tooling a GitHub-hosted runner carries and the suites call (ps, pgrep,
# rsync, xxd, sqlite3, column, ...); the minimal ubuntu base has none of it. The third
# line is what the suites need beyond that: bison + gcc + libc6-dev build the bwk awk,
# cron gives crontab, python-is-python3 the bare `python` the obsidian-triage suites
# call, python3-yaml the PyYAML a suite imports, zsh runs the escape-corpus zsh shapes,
# fish and zsh parse the remote-setup guide's commands.
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      at bubblewrap ca-certificates curl ffmpeg=7:6.1.* gh git jq \
      python3-pip shellcheck socat sudo unzip xz-utils \
      bsdextrautils expect file gawk iproute2 iputils-ping less lsof make \
      netcat-openbsd openssh-client openssh-server patch procps psmisc rsync sqlite3 tmux tree \
      wget xxd zip zstd \
      bison cron fish gcc libc6-dev python-is-python3 python3-yaml zsh=5.9-* \
 && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_*

# runner: uid/gid 1001 like the GitHub-hosted runner user, so a job that runs as it
# owns the checkout the host runner created, and the suites do not run as root
# (a root uid reads mode-000 files). Passwordless sudo, as on the hosted runner.
RUN groupadd -g 1001 runner \
 && useradd -m -u 1001 -g 1001 -s /bin/bash runner \
 && printf 'runner ALL=(ALL) NOPASSWD: ALL\n' > /etc/sudoers.d/runner \
 && chmod 0440 /etc/sudoers.d/runner

# node: one exact release, sha256-verified against the hash pinned above.
RUN tgz="node-v${NODE_VERSION}-linux-x64.tar.xz" \
 && curl -fsSLO "https://nodejs.org/dist/v${NODE_VERSION}/$tgz" \
 && echo "${NODE_SHA256}  $tgz" | sha256sum -c - \
 && tar -xJf "$tgz" -C /usr/local --strip-components=1 \
 && rm -f "$tgz" \
 && node --version | grep -qx "v${NODE_VERSION}"

RUN curl -fsSL -o /tmp/bun.zip "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64.zip" \
 && echo "${BUN_SHA256}  /tmp/bun.zip" | sha256sum -c - \
 && unzip -q /tmp/bun.zip -d /tmp/bun \
 && install -m 755 /tmp/bun/bun-linux-x64/bun /usr/local/bin/bun \
 && rm -rf /tmp/bun /tmp/bun.zip

RUN curl -fsSL -o /tmp/gitleaks.tgz "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
 && echo "${GITLEAKS_SHA256}  /tmp/gitleaks.tgz" | sha256sum -c - \
 && tar -xzf /tmp/gitleaks.tgz -C /usr/local/bin gitleaks \
 && rm -f /tmp/gitleaks.tgz

# shfmt: the bash-ast engine the write-fence hooks parse with.
RUN curl -fsSL -o /tmp/shfmt "https://github.com/mvdan/sh/releases/download/v${SHFMT_VERSION}/shfmt_v${SHFMT_VERSION}_linux_amd64" \
 && echo "${SHFMT_SHA256}  /tmp/shfmt" | sha256sum -c - \
 && install -m 755 /tmp/shfmt /usr/local/bin/shfmt \
 && rm -f /tmp/shfmt

# jq: one exact release in /usr/local/bin, ahead of apt's 1.7 in /usr/bin. The bash-ast
# engine's jq programs need 1.8: jq 1.7 rejects an object value that is a bare
# binary expression, and the engine then denies every command.
RUN curl -fsSL -o /tmp/jq "https://github.com/jqlang/jq/releases/download/jq-${JQ_VERSION}/jq-linux-amd64" \
 && echo "${JQ_SHA256}  /tmp/jq" | sha256sum -c - \
 && install -m 755 /tmp/jq /usr/local/bin/jq \
 && rm -f /tmp/jq \
 && jq --version | grep -qx "jq-${JQ_VERSION}" \
 && jq -n '{a: [1] + [2]}' >/dev/null

# uv: check-uv-lock.sh and the graphify install path.
RUN curl -fsSL -o /tmp/uv.tgz "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz" \
 && echo "${UV_SHA256}  /tmp/uv.tgz" | sha256sum -c - \
 && tar -xzf /tmp/uv.tgz --no-same-owner -C /usr/local/bin --strip-components=1 uv-x86_64-unknown-linux-gnu/uv uv-x86_64-unknown-linux-gnu/uvx \
 && rm -f /tmp/uv.tgz

RUN mkdir -p /usr/local/share/himmel-ci \
 && tgz=/usr/local/share/himmel-ci/bash-3.2.57.tar.gz \
 && { curl -fsSL --retry 3 -o "$tgz" https://ftpmirror.gnu.org/gnu/bash/bash-3.2.57.tar.gz \
   || curl -fsSL --retry 3 -o "$tgz" https://mirrors.kernel.org/gnu/bash/bash-3.2.57.tar.gz \
   || curl -fsSL --retry 3 -o "$tgz" https://ftp.gnu.org/gnu/bash/bash-3.2.57.tar.gz; } \
 && echo "${BASH32_SHA256}  $tgz" | sha256sum -c - \
 && chmod 0644 "$tgz"

# pre-commit, its whole dependency closure and the shellcheck rev the pre-commit hook
# pins, from hashed requirements files (uv pip compile --generate-hashes; the header of
# each file says how to refresh it). --require-hashes refuses any file whose hash is not
# listed, so a republished or tampered release fails the build; --only-binary=:all: keeps
# pip from building an sdist (setup.py runs at install time). pip puts shellcheck in
# /usr/local/bin, ahead of the apt 0.9.0 in /usr/bin.
COPY requirements-ci.txt requirements-shellcheck.txt requirements-ruff.txt /tmp/
RUN python3 -m pip install --no-cache-dir --break-system-packages --ignore-installed --require-hashes --only-binary=:all: \
      -r /tmp/requirements-ci.txt -r /tmp/requirements-shellcheck.txt -r /tmp/requirements-ruff.txt \
 && rm -f /tmp/requirements-ci.txt /tmp/requirements-shellcheck.txt /tmp/requirements-ruff.txt

# The eMudhra CA compromise (Mozilla bug 2083449) removed emSign ECC Root CA - G3 from the
# trust stores. The apt ca-certificates above is unpinned, so a rebuild takes the fixed
# package; this fails the build if the distrusted root is still in the bundle.
RUN ! find /usr/share/ca-certificates /etc/ssl/certs -name 'emSign_ECC_Root_CA_-_G3*' | grep -q .

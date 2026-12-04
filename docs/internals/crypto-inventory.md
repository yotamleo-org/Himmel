# Cryptography inventory

This page lists every cryptographic primitive himmel's `scripts/` uses and
says whether it is safe against a quantum attacker. Shor's algorithm breaks
classical public-key crypto (Ed25519, ECDH, RSA). Grover's algorithm only
halves the security level of hashes and MACs, so SHA-256 and HMAC-SHA256 stay
safe.

Source: greps across `scripts/` for `createHmac`, `createHash`, `sign`,
`verify`, `generateKeyPairSync`, `ed25519`, `hashlib`, `hmac`, `openssl`,
SSH key types and `KexAlgorithms` (2026-12-04). Versions are
from the station on the same date.

## Signatures

| Where | Primitive | Quantum-safe |
|-------|-----------|--------------|
| Peer-bridge envelopes (`scripts/peer-bridge/sign.ts`, `#env:v2`) | Hybrid Ed25519 + ML-DSA-44. Both signatures must verify (a mandatory AND). | Yes, via ML-DSA-44 |
| `/pr-check` floor stamp (`scripts/cr/claude-floor.mjs`) | Ed25519 (`generateKeyPairSync("ed25519")`, `crypto.sign` / `crypto.verify`) | No |

The peer bridge uses ML-DSA-44 rather than ML-DSA-65. An ML-DSA-65
signature is 4,412 characters in base64url, which is more than Telegram's
4,096-character message limit. Its human out-of-band pairing fingerprint is
80 bits (20 hex chars of SHA-256 over both public keys), giving ~40 bits of
idealized Grover margin for pairing-time verification; that is a separate,
shorter human check and not the security level of ML-DSA-44 signatures.

The floor stamp is a local, short-lived tamper check on a review artifact. It
is not stored or sent off the station.

## MACs

All are HMAC-SHA256 and quantum-safe.

| Where | Purpose |
|-------|---------|
| `scripts/peer-bridge/chain.ts`, `scripts/peer-bridge/digests.ts` | Tap and ack MACs on the peer bridge |
| `scripts/jira/src/release/ledger.ts` | Release-ledger row MAC |
| `scripts/cr/ledger-amend-auth.js` | CR ledger amendment authorization |
| `scripts/lib/go-gate.sh` | Chief GO MAC. HMAC is built by hand (RFC 2104) over `openssl dgst -sha256 -binary`, with a key from `openssl rand -hex 32`. |
| `scripts/alibaba/create-monitoring-key.ts` | Alibaba Cloud API request signing (`ACS3-HMAC-SHA256`) |

`scripts/lib/afk-sudo/approval_broker.py` computes TOTP codes with
HMAC-SHA1 (RFC 6238). HMAC-SHA1 is still a sound MAC, and Grover's algorithm
does not change that. `hmac.compare_digest` and `timingSafeEqual` do the
constant-time comparisons.

## Hashes

| Primitive | Where | Use | Quantum-safe |
|-----------|-------|-----|--------------|
| SHA-256 | `createHash("sha256")` (about 120 calls), `hashlib.sha256` (about 120 calls), `sha256sum` / `shasum -a 256` / `openssl dgst -sha256` in shell | Content digests, ledger record hashes (`afk_sudo.py` `rec_hash`), cache keys, integrity pins | Yes |
| SHA-512-crypt | `scripts/machine-setup/make-cloudinit-seed.py` (stdlib `crypt`, or `openssl passwd -6`) | VM console password hash in the cloud-init seed (`ssh_pwauth: false`, console-only) | Hash primitive yes; offline guessing resistance depends on password entropy |
| SHA-1 | `scripts/hooks/hook-integrity.js`, `scripts/hooks/guardrail-block.mjs` | Git object IDs (`blob <size>\0<body>`), which must match git's own hash; `guardrail-block.mjs` uses SHA-256 for SHA-256 repos | Not a security boundary; follows the repo's git object format |
| SHA-1 | `hashlib.sha1` in `chain-graph.py`, `vmsdk.py`, `fold-chat-history.py`, `himmel_report.py`; `createHash("sha1")` in `scripts/config-ui/projects.ts` | Short IDs and cache keys | Not a security use |
| MD5 | `md5sum` in `scripts/eval/ci-metrics.sh` | Cache key | Not a security use |

## Randomness

`randomBytes`, `randomUUID`, Python `secrets` and `openssl rand -hex` (in
about 46 non-test files) all read the OS CSPRNG. Quantum computers do not
weaken a CSPRNG.

## Transport and SSH key exchange

| Link | Key exchange | Quantum-safe |
|------|--------------|--------------|
| Station OpenSSH 10.6p2 (OpenSSL 4.1.1) | Hybrid `mlkem768x25519-sha256` is the default | Yes |
| VM guests (sshd) | `make-cloudinit-seed.py` writes `/etc/ssh/sshd_config.d/90-pq-kex.conf` with a PQ-first `KexAlgorithms`, filtered by `ssh -Q kex`, then `curve25519-sha256` and `curve25519-sha256@libssh.org` (see [VirtualBox VMs](../setup/vms.md#cloud-init-seed)) | Yes for OpenSSH clients supporting `mlkem768x25519-sha256` or `sntrup761x25519-sha512`; no for older clients (`curve25519-sha256`) and `vmsdk.py` (Paramiko 5.0.0, `curve25519-sha256@libssh.org`), which negotiate the classical fallback |
| `vmsdk.py` to VM guests | Paramiko 5.0.0 in `~/.himmel/vm-venv` uses `curve25519-sha256@libssh.org` | No |
| TLS from Node 26.13 | OpenSSL 4.1.1 | Hybrid ML-KEM when the server supports it |
| TLS from Bun 1.4.5 | BoringSSL | Not verified: BoringSSL supports `X25519MLKEM768`, but whether Bun offers it by default was not checked |
| TLS from Python 3.14 | OpenSSL 3.5.10 | Hybrid ML-KEM when the server supports it |
| rclone 1.76.0 to Google Drive | Go 1.27.3 `crypto/tls` | Hybrid ML-KEM (`X25519MLKEM768`) |

## Outside himmel's control or scope

- **Tailscale (1.104.7).** WireGuard uses Curve25519 key exchange. It is not
  post-quantum, and only Tailscale can change it.
- **Google Drive at rest.** Google manages the encryption keys.
- **Git commit and tag signing.** The station signs with an SSH key
  (`gpg.format=ssh`), which is Ed25519. Test suites turn signing off with
  `commit.gpgsign=false`.
- **SSH user and host authentication keys.** `~/.ssh/id_ed25519` and the
  guests' host keys are Ed25519. They stay classical until OpenSSH ships a
  post-quantum signature algorithm. `make-cloudinit-seed.py` also accepts
  `ssh-rsa`, `ssh-dss`, `ecdsa-sha2-nistp*` and `sk-*` public keys.
- **Paramiko 5.0.0.** Paramiko 5.1.0 adds `mlkem768x25519-sha256`
  (`KexMLKEM768X25519`). Once `vm-venv` runs 5.1.0 or later and the guests
  run Ubuntu 26.04 or later, the VM drop-in can drop the curve25519 fallback.

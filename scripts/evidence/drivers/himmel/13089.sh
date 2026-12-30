#!/usr/bin/env bash
# evidence: poc.sh renders nginx_conf with map_hash_bucket_size 256 inside http, so a token map key of host address, guest address and Bearer hmv-step4-<32 hex>, 76 bytes against nginx's default 64, no longer stops nginx -s reload with "could not build map_hash".
# verify: fix
# mutate: scripts/vm/microvm/poc.sh::map_hash_bucket_size 256;
# not-shown: a real nginx reload on the GCP guest host; the config is rendered by nginx_conf and its bucket size compared with the key length, and nginx -t runs only where nginx is installed (https://nginx.org/en/docs/http/ngx_http_map_module.html)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
p=scripts/vm/microvm/poc.sh
[ -f "$p" ] || { echo "setup: $p absent"; exit 2; }
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
mkdir -p "$HIMMEL_TMP_ROOT" || fail "no scratch root"
. scripts/lib/prim.sh || fail "no prim.sh"
w="$(tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$w"' EXIT

conf="$(
    # shellcheck source=/dev/null
    . "$p" || exit 1
    kc="$w/key.conf"
    export SCRATCH="$w" NGX_TOKENS="$w/tokens.conf" NGX_KEY="$kc"
    printf '"%s|%s|Bearer hmv-step4-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" 1;\n' "$(slot_host 0)" "$(slot_guest 0)"
    nginx_conf https://api.example.invalid api.example.invalid
)" || fail "poc.sh would not source or render"
key="${conf%%$'\n'*}"
conf="${conf#*$'\n'}"
echo "1. token map key bytes: ${#key} (nginx default bucket 64)"
size="$(printf '%s\n' "$conf" | awk '/^http \{/{h=1} h && $1=="map_hash_bucket_size"{gsub(";","",$2); print $2; exit}')"
echo "2. map_hash_bucket_size inside http: ${size:-absent}"
[[ "$size" =~ ^[0-9]+$ ]] || fail "no map_hash_bucket_size inside http"
[ "$size" -ge 128 ] && [ "$size" -gt "${#key}" ] || fail "bucket $size does not cover a ${#key} byte key"

echo 'EVIDENCE-CLAIM holds'

#!/usr/bin/env bash
# evidence: provider-instances.sh --only codex_design writes that one instance while an unrelated Codex profile's check errors.
# not-shown: a live T3 Code server or the real Codex and Antigravity profile checks, which are stubbed here.
# mutate: scripts/t3/provider-instances.sh:167
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
tree=$PWD
gen="$tree/scripts/t3/provider-instances.sh"
work="$(mktemp -d "${TMPDIR:?}/ev-12709.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" || fail "no scratch home"

cat >"$work/codex.sh" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --list) printf '%s\n' design creative ;;
  --check)
    if [ "$3" = creative ]; then echo "creative check blew up" >&2; exit 2; fi
    echo "OK codex_$3" ;;
  --instance) printf '{"homePath":"/h/%s"}\n' "$2" ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit 0\n' >"$work/agy.sh"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "${2:-}" = --mcp-config ] || echo "/stable/h/$1.json"\n' >"$work/resolver.sh"
chmod +x "$work/resolver.sh"
printf '{"providerInstances":{}}' >"$work/settings.json"

HOME="$work/home" T3_PI_PROFILES=alpha T3_PI_RESOLVER="$work/resolver.sh" \
    T3_PI_AGY_PROFILES="$work/agy.sh" T3_PI_CODEX_PROFILES="$work/codex.sh" \
    bash "$gen" --apply --only codex_design --settings-file "$work/settings.json" >"$work/out" 2>"$work/err"
rc=$?
keys="$(jq -c '.providerInstances | keys' "$work/settings.json")"
echo "--only codex_design: exit $rc, instances written $keys"
grep -v '^provider-instances: applied' "$work/err"
[ "$rc" = 0 ] || fail "--only codex_design exited $rc"
[ "$keys" = '["codex_design"]' ] || fail "instances written: $keys"
echo "EVIDENCE-CLAIM holds"

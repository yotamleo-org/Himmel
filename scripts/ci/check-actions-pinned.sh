#!/usr/bin/env bash
# scripts/ci/check-actions-pinned.sh — assert every non-local GitHub Action
# `uses:` is pinned to a full 40-hex commit SHA.
# Exit: 0 — every non-local `uses:` is SHA-pinned (or no scan path exists) 1 — at least one unpinned `uses:` found 2 — the scan itself failed (e.g. an unreadable file)
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-actions-pinned.sh: every non-local GitHub Action `uses:` is pinned to a 40-hex commit SHA.
Usage: check-actions-pinned.sh [scan-path ...]    (default: .github)
Exempt: local `./` refs and `docker://` refs pinned by sha256 digest. A `uses:`, `container:` or
`image:` key inside a YAML flow mapping is refused.
Exit: 0 all pinned (or no scan path exists), 1 unpinned or refused line found, 2 the scan failed.
EOF
  exit 2 ;;
esac

if [ "$#" -gt 0 ]; then
  scan_targets=("$@")
else
  scan_targets=(.github)
fi

existing=()
for t in "${scan_targets[@]}"; do
  [ -e "$t" ] && existing+=("$t")
done
[ "${#existing[@]}" -eq 0 ] && exit 0

sep=$'\001'
found=$(grep -rnHE --null --include='*.yml' --include='*.yaml' \
  "^[[:space:]]*-?[[:space:]]*[\"']?uses[\"']?[[:space:]]*:" "${existing[@]}" | tr '\0' "$sep")
rc=$?
if [ "$rc" -gt 1 ]; then
  printf 'ERROR: scanning for uses: lines failed (grep rc=%s)\n' "$rc" >&2
  exit 2
fi

head_re="^[^${sep}]*${sep}[0-9]+:[[:space:]]*-?[[:space:]]*[\"']?uses[\"']?[[:space:]]*:[[:space:]]*[\"']?"
matches=$(printf '%s\n' "$found" \
  | grep -vE "${head_re}(\./|docker://[^[:space:]]*@sha256:[0-9a-f]{64}[\"']?([[:space:]]|\$))" \
  | grep -vE "${head_re}[^[:space:]\"'@#]+@[0-9a-f]{40}[\"']?([[:space:]]|\$)" \
  | grep -E "${head_re}" || true)

if [ -n "$matches" ]; then
  printf 'ERROR: GitHub Action not pinned to a full 40-hex commit SHA:\n'
  printf '%s\n' "$matches" | tr "$sep" ':'
  printf 'Pin as: uses: owner/repo@<40-hex-sha> # vX.Y.Z  (gh api repos/owner/repo/commits/<tag> --jq .sha)\n'
  exit 1
fi

found=$(grep -rnHE --null --include='*.yml' --include='*.yaml' \
  "^[[:space:]]*-?[[:space:]]*[\"']?(container|image)[\"']?[[:space:]]*:[[:space:]]*[^[:space:]#]" "${existing[@]}" | tr '\0' "$sep")
rc=$?
if [ "$rc" -gt 1 ]; then
  printf 'ERROR: scanning for container image lines failed (grep rc=%s)\n' "$rc" >&2
  exit 2
fi

digest_re='^[^[:space:]@]+@sha256:[0-9a-f]{64}$'
ref_re='(vars|github)\.[A-Za-z0-9_.]+'
key_re="^[[:space:]]*-?[[:space:]]*[\"']?[A-Za-z0-9_.-]+[\"']?[[:space:]]*:([[:space:]]|\$)"
unpinned=()
while IFS= read -r line; do
  [ -n "$line" ] || continue
  value=$(printf '%s\n' "${line#*"$sep"}" | sed -E "s/^[0-9]+:[[:space:]]*-?[[:space:]]*[\"']?(container|image)[\"']?[[:space:]]*:[[:space:]]*//; s/[[:space:]]+#.*\$//")
  if [[ "$value" == \"*\" ]]; then value=${value#\"}; value=${value%\"}; fi
  if [[ "$value" == \'\$\{\{*\' ]]; then value=${value#\'}; value=${value%\'}; value=${value//\'\'/\'}; fi
  if [[ "$value" == \$\{\{* ]]; then
    cond=$(sed -E "s/^\\$\\{\\{//; s/\\}\\}\$//; s/${ref_re}[[:space:]]*(==|!=)[[:space:]]*('[^']*'|${ref_re})//g; s/'[^']*'[[:space:]]*(==|!=)[[:space:]]*${ref_re}//g" <<< "$value")
    literals=$(grep -oE "'[^']*'" <<< "$cond" | tr -d "'")
    ok=1
    [[ "$value" == *\}\} ]] || ok=0
    [ -n "$literals" ] || ok=0
    [ -z "$(sed -E "s/'[^']*'//g; s/vars\.[A-Za-z0-9_]+//g; s/&&|\|\||[!()[:space:]]//g" <<< "$cond")" ] || ok=0
    while IFS= read -r lit; do
      [ -n "$lit" ] && ! [[ "$lit" =~ $digest_re ]] && ok=0
    done <<< "$literals"
  else
    value=${value#\'}; value=${value%\'}
    ok=0
    [[ "$value" =~ $digest_re ]] && ok=1
  fi
  rest=${line#*"$sep"}
  key_prefix=$(sed -E 's/^([[:space:]]*-?[[:space:]]*).*/\1/' <<< "${rest#*:}")
  folded=$(awk -v n="${rest%%:*}" -v kc="${#key_prefix}" -v kre="$key_re" '
    NR <= n || /^[[:space:]]*$/ { next }
    { match($0, /^[ \t]*/); if (RLENGTH > kc && $0 !~ kre) print "y"; exit }' "${line%%"$sep"*}")
  [ -z "$folded" ] || ok=0
  [ "$ok" -eq 1 ] || unpinned+=("$line")
done <<< "$found"

if [ "${#unpinned[@]}" -gt 0 ]; then
  printf 'ERROR: container image not pinned by @sha256: digest:\n'
  printf '%s\n' "${unpinned[@]}" | tr "$sep" ':'
  printf 'Pin as: image: registry/name@sha256:<64-hex>  (docker buildx imagetools inspect <ref>)\n'
  exit 1
fi

flow=$(grep -rnHE --include='*.yml' --include='*.yaml' \
  "(^|[^{\$])\{[[:space:]]*([^}]*,[[:space:]]*)?[\"']?(uses|container|image)[\"']?[[:space:]]*:" "${existing[@]}")
rc=$?
if [ "$rc" -gt 1 ]; then
  printf 'ERROR: scanning for flow-mapping keys failed (grep rc=%s)\n' "$rc" >&2
  exit 2
fi
if [ -n "$flow" ]; then
  printf 'ERROR: uses/container/image key in a YAML flow mapping (not scanned; write it in block form):\n%s\n' "$flow"
  exit 1
fi

exit 0

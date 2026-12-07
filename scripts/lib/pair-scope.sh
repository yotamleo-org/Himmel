#!/usr/bin/env bash
# pair-scope.sh: prints one scope line for a head (single off, single base=<B>, pair blast|trust base=<B> <path>, pair refused base=<B>|none <why>).
# Usage: pair-scope.sh --root <checkout> --branch <b> --head <full sha> --default <name>
set -uo pipefail
_ps_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() { echo "usage: pair-scope.sh --root <checkout> --branch <b> --head <40-hex sha> --default <name>" >&2; exit 2; }
root="" branch="" head="" default=""
while [ $# -gt 0 ]; do
  case "$1" in
    --root) [ $# -ge 2 ] || usage; root="$2"; shift 2 ;;
    --branch) [ $# -ge 2 ] || usage; branch="$2"; shift 2 ;;
    --head) [ $# -ge 2 ] || usage; head="$2"; shift 2 ;;
    --default) [ $# -ge 2 ] || usage; default="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -n "$root" ] && [ -n "$branch" ] && [ -n "$default" ] || usage
printf '%s' "$head" | grep -qE '^[0-9a-f]{40}$' || usage
git check-ref-format "refs/heads/$default" >/dev/null 2>&1 || usage

say() { printf '%s\n' "$*"; exit 0; }

# shellcheck source=scripts/lib/resolve-node.sh
node=$(command -v node 2>/dev/null) || node=$(. "$_ps_dir/resolve-node.sh" 2>/dev/null && resolve_node) || node=""
[ -n "$node" ] || say "pair refused base=none no-node"
anchor="$(cd "$_ps_dir/../.." && pwd -P)"

registry=$("$node" -e '
  const { baseRegistry } = require(process.argv[1]);
  const reg = baseRegistry(process.argv[2]);
  process.stdout.write(Object.prototype.hasOwnProperty.call(reg, "pair_scope") ? "set\t" + JSON.stringify(reg.pair_scope) : "absent");
' "$_ps_dir/../cr/critic-pair.cjs" "$anchor" 2>/dev/null) || say "pair refused base=none registry-unreadable"
[ "$registry" != absent ] || say "single off"
scope_json="${registry#set$'\t'}"

git -C "$root" cat-file -e "$head^{commit}" 2>/dev/null || say "pair refused base=none head-missing"
origin_ref="refs/remotes/origin/$default"
origin_sha=$(git -C "$root" rev-parse --verify -q "$origin_ref^{commit}" 2>/dev/null) || say "pair refused base=none origin-ref-missing"
base=$(git -C "$root" merge-base "$head" "$origin_sha" 2>/dev/null) || base=""
printf '%s' "$base" | grep -qE '^[0-9a-f]{40}$' || say "pair refused base=none no-merge-base"

case "$scope_json" in
  '"blast"') scope=blast ;;
  '"trust"') scope=trust ;;
  *) say "pair refused base=$base invalid-pair-scope" ;;
esac

found=$(git -C "$root" -c core.quotePath=false diff --no-renames --name-only -z "$base" "$head" 2>/dev/null \
  | "$node" -e '
    const { inScope } = require(process.argv[1]);
    const paths = require("fs").readFileSync(0, "utf8").split("\0").filter(Boolean);
    const hit = paths.find(inScope);
    process.stdout.write(hit === undefined ? "none" : "hit\t" + hit);
  ' "$_ps_dir/../cr/blast-scope.cjs" 2>/dev/null) || say "pair refused base=$base diff-failed"
case "$found" in
  "hit"$'\t'*)
    hit="${found#hit$'\t'}"
    case "$hit" in *[[:cntrl:]]*) say "pair refused base=$base unprintable-path" ;; esac
    say "pair blast base=$base $hit" ;;
esac

[ "$scope" = trust ] || say "single base=$base"

local_sha=$(git -C "$root" rev-parse --verify -q "refs/heads/$default^{commit}" 2>/dev/null) || local_sha=""
[ "$local_sha" = "$origin_sha" ] || say "pair refused base=$base default-ref-differs"
git_common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || say "pair refused base=$base no-common-dir"
answer=$( (
  # shellcheck source=scripts/lib/go-gate.sh
  . "$_ps_dir/go-gate.sh" >/dev/null 2>&1 || exit 97
  declare -F trust_path_check >/dev/null 2>&1 || exit 97
  trust_path_check "local:$git_common" "br-$branch" "$head" "$default" "$anchor" 2>/dev/null
) ) && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  case "$answer" in
    none) say "single base=$base" ;;
    not-adopted) say "pair refused base=$base not-adopted" ;;
    "hit "?*)
      hit="${answer#hit }"
      case "$hit" in *[[:cntrl:]]*) say "pair refused base=$base unprintable-path" ;; esac
      say "pair trust base=$base $hit" ;;
  esac
fi
say "pair refused base=$base trust-check-refused"

#!/usr/bin/env bash
# pair-scope.sh: prints one scope line for a head (single off, single base=<B>, pair blast|trust base=<B> <path>, pair refused base=<B>|none <why>).
set -uo pipefail
if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "pair-scope: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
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
grep -qE '^[0-9a-f]{40}$' <<<"$head" || usage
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
' "$_ps_dir/../handover/critic-pair.cjs" "$anchor" 2>/dev/null) || say "pair refused base=none registry-unreadable"
[ "$registry" != absent ] || say "single off"
scope_json="${registry#set$'\t'}"

git -C "$root" cat-file -e "$head^{commit}" 2>/dev/null || say "pair refused base=none head-missing"
origin_ref="refs/remotes/origin/$default"
origin_sha=$(git -C "$root" rev-parse --verify -q "$origin_ref^{commit}" 2>/dev/null) || say "pair refused base=none origin-ref-missing"
mbase=$(git -C "$root" merge-base "$head" "$origin_sha" 2>/dev/null) || mbase=""
grep -qE '^[0-9a-f]{40}$' <<<"$mbase" || say "pair refused base=none no-merge-base"

case "$scope_json" in
  '"blast"') scope=blast ;;
  '"trust"') scope=trust ;;
  *) say "pair refused base=$mbase invalid-pair-scope" ;;
esac

found=$(git -C "$root" -c core.quotePath=false diff --no-renames --name-only -z "$mbase" "$head" 2>/dev/null \
  | "$node" -e '
    const { inScope } = require(process.argv[1]);
    const paths = require("fs").readFileSync(0, "utf8").split("\0").filter(Boolean);
    const hit = paths.find(inScope);
    process.stdout.write(hit === undefined ? "none" : /[\x00-\x1f\x7f-\x9f]/.test(hit) ? "ctl" : "hit\t" + hit);
  ' "$_ps_dir/../handover/blast-scope.cjs" 2>/dev/null) || say "pair refused base=$mbase diff-failed"
case "$found" in
  ctl) say "pair refused base=$mbase unprintable-path" ;;
  "hit"$'\t'*) say "pair blast base=$mbase ${found#hit$'\t'}" ;;
esac

[ "$scope" = trust ] || say "single base=$mbase"

local_sha=$(git -C "$root" rev-parse --verify -q "refs/heads/$default^{commit}" 2>/dev/null) || local_sha=""
[ "$local_sha" = "$origin_sha" ] || say "pair refused base=$mbase default-ref-differs"
git_common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || say "pair refused base=$mbase no-common-dir"
answer=$( (
  # shellcheck source=scripts/lib/go-gate.sh
  . "$_ps_dir/go-gate.sh" >/dev/null 2>&1 || exit 97
  declare -F trust_path_check >/dev/null 2>&1 || exit 97
  trust_path_check "local:$git_common" "br-$branch" "$head" "$default" "$anchor" 2>/dev/null
) ) && rc=0 || rc=$?
if [ "$rc" -eq 0 ]; then
  case "$answer" in
    none) say "single base=$mbase" ;;
    not-adopted) say "pair refused base=$mbase not-adopted" ;;
    "hit "?*)
      hit="${answer#hit }"
      case "$hit" in *[[:cntrl:]]*) say "pair refused base=$mbase unprintable-path" ;; esac
      say "pair trust base=$mbase $hit" ;;
  esac
fi
say "pair refused base=$mbase trust-check-refused"

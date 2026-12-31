#!/usr/bin/env bash
# check-hooks-on-pr-range.sh — re-run a pre-push gate over a PR's range in CI,
# so a commit made with --no-verify cannot skip it.
# Exit: the helper's / hook's own exit code; 2 = cannot resolve the range.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
check-hooks-on-pr-range.sh: re-run a pre-push gate over a PR's range in CI.
Usage: check-hooks-on-pr-range.sh --attest <platforms|security> [--base <sha>]
       check-hooks-on-pr-range.sh [--base <sha>] -- <hook> [args...]    (<hook>: scripts/hooks/check-*.sh)
--attest: some non-merge commit of the range must carry that trailer; Dependabot as the PR author is exempt.
Hook mode runs the unchanged hook in a throw-away clone that looks like a feature branch, with gh failing.
With no base it passes, except on a pull_request event, where an unresolved or empty range or a
shallow checkout is exit 2.
Exit: the helper's or hook's own code (--attest: 0 attested, 1 trailer missing), 2 cannot evaluate.
EOF
  exit 2 ;;
esac

no_range() {
  if [ "${GITHUB_EVENT_NAME:-}" = pull_request ]; then
    echo "ERR hooks-on-range: $1 on a pull_request event" >&2; exit 2
  fi
  echo "hooks-on-range: $1 — nothing to check"; exit 0
}

ATTEST=""
BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --attest)
      [ $# -ge 2 ] || { echo "ERR hooks-on-range: --attest needs platforms or security" >&2; exit 2; }
      case "$2" in
        platforms|security) ATTEST="$2" ;;
        *) echo "ERR hooks-on-range: --attest takes platforms or security, got '$2'" >&2; exit 2 ;;
      esac
      shift 2 ;;
    --base)
      [ $# -ge 2 ] || { echo "ERR hooks-on-range: --base needs a value" >&2; exit 2; }
      BASE="$2"; shift 2 ;;
    --) shift; break ;;
    *) echo "ERR hooks-on-range: unknown arg '$1'" >&2; exit 2 ;;
  esac
done

REPO="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "ERR hooks-on-range: not in a git checkout" >&2; exit 2; }
HOOKS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [ -z "$ATTEST" ]; then
  [ $# -ge 1 ] || { echo "ERR hooks-on-range: no hook given after --" >&2; exit 2; }
  HOOK="$1"; shift
  case "$HOOK" in
    scripts/hooks/check-*.sh) ;;
    *) echo "ERR hooks-on-range: hook must be scripts/hooks/check-*.sh, got '$HOOK'" >&2; exit 2 ;;
  esac
  [ -f "$HOOKS/$HOOK" ] || { echo "ERR hooks-on-range: $HOOK not found" >&2; exit 2; }
else
  author="$(printf '%s' "${TICKET_ID_TRUSTED_AUTHOR:-}" | tr '[:upper:]' '[:lower:]')"
  case "$author" in
    dependabot|'dependabot[bot]')
      echo "hooks-on-range: bot PR author '$author' — attestation skipped"
      exit 0 ;;
  esac
fi

if [ "${GITHUB_EVENT_NAME:-}" = pull_request ] \
  && [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" != false ]; then
  echo "ERR hooks-on-range: shallow checkout on a pull_request event (needs fetch-depth: 0)" >&2; exit 2
fi

want="${BASE:-${COMMIT_RANGE_BASE:-}}"
merge_ref=0
if git rev-parse --verify --quiet 'HEAD^2' >/dev/null 2>&1; then
  merge_ref=1
  case "${GITHUB_REF:-}" in
    refs/pull/*/merge) ;;
    *)
      # shellcheck source=../lib/review-default-base.sh
      . "$HOOKS/scripts/lib/review-default-base.sh" || { echo "ERR hooks-on-range: cannot load scripts/lib/review-default-base.sh" >&2; exit 2; }
      default="$(cr_default_base_ref)" || default=""
      for upstream in "$want" "$default"; do
        [ -n "$upstream" ] || continue
        if git merge-base --is-ancestor 'HEAD^2' "$upstream" 2>/dev/null; then
          merge_ref=0
          if [ "$upstream" != "$want" ]; then
            want="$(git merge-base "$upstream" HEAD)" \
              || { echo "ERR hooks-on-range: no merge base of $upstream and HEAD" >&2; exit 2; }
          fi
          break
        fi
      done ;;
  esac
fi
if [ "$merge_ref" = 1 ]; then
  base="$(git rev-parse 'HEAD^1')"
  tip="$(git rev-parse 'HEAD^2')"
else
  if [ -z "$want" ]; then
    no_range "no PR range (not a merge ref, no --base)"
  fi
  base="$(git rev-parse --verify --quiet "$want^{commit}" 2>/dev/null)" \
    || { echo "ERR hooks-on-range: base '$want' does not resolve to a commit" >&2; exit 2; }
  tip="$(git rev-parse HEAD)"
fi
head="$(git rev-parse HEAD)"

commits="$(git rev-list "$base..$tip")" \
  || { echo "ERR hooks-on-range: rev-list $base..$tip failed" >&2; exit 2; }
if [ -z "$commits" ]; then
  no_range "no commits in $base..$tip"
fi

if [ -n "$ATTEST" ]; then
  cd "$REPO" || exit 2
  exec bash "$HOOKS/scripts/lib/attest-trailers.sh" range "$base" "$tip" --only "$ATTEST"
fi

# shellcheck source=../lib/prim.sh
. "$HOOKS/scripts/lib/prim.sh" || { echo "ERR hooks-on-range: cannot load scripts/lib/prim.sh" >&2; exit 2; }
tmp="$(tmpdir)" || { echo "ERR hooks-on-range: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin" || exit 2
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"

clone="$tmp/clone"
git clone -q --shared --no-checkout "$REPO" "$clone" 2>/dev/null \
  || { echo "ERR hooks-on-range: cannot clone $REPO" >&2; exit 2; }
if ! git -C "$clone" update-ref refs/remotes/origin/main "$base" \
  || ! git -C "$clone" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main; then
  echo "ERR hooks-on-range: cannot set base ref" >&2; exit 2
fi

git -C "$clone" checkout -q -B ci-pr-range "$head" \
  || { echo "ERR hooks-on-range: cannot check out the range" >&2; exit 2; }
: > "$clone/.himmel-dev"

cd "$clone" || exit 2
PATH="$tmp/bin:$PATH" \
  PLATFORMS_TESTED_NO_FETCH=1 SECURITY_REVIEW_NO_FETCH=1 DOC_GUARD_NO_FETCH=1 \
  env -u PLATFORMS_TESTED_OK -u SKIP_SECURITY_REVIEW -u DOC_GUARD_OK \
  bash "$HOOKS/$HOOK" "$@"

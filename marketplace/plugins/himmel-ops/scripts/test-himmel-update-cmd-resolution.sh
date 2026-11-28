#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-himmel-update-cmd-resolution.sh -- F2-SC1b. The himmel-update
# slash commands carry an embedded REPO-resolution snippet so they run from ANY
# directory ($HIMMEL_REPO -> git toplevel -> canonical install path -> error).
# This test EXTRACTS that snippet from the command file (single source of truth,
# so the test can't drift from the prose) and exercises every branch.
# bash-only (the snippet is bash inside the command). Needs git.
# HIMMEL_REPO is never exported globally here (only via per-call env prefix) so
# the unset-cases see it genuinely absent.
set -u
unset HIMMEL_REPO 2>/dev/null || true
here="$(cd "$(dirname "$0")" && pwd)"
cmd="$here/../commands/himmel-update.md"
[ -f "$cmd" ] || { echo "FATAL: $cmd not found"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "FATAL: git required for the git-toplevel case"; exit 2; }
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

snippet="$(awk '/^REPO="/{f=1} f{print} /cannot locate himmel checkout/{exit}' "$cmd")"
[ -n "$snippet" ] || { echo "FATAL: could not extract resolver snippet from $cmd"; exit 2; }

run_resolver(){ ( eval "$snippet" && printf '%s' "$REPO" ) 2>/dev/null; }

td="$(mktemp -d)"
trap 'rm -rf "$td"' EXIT
empty_home="$td/empty-home"; mkdir -p "$empty_home"

clone="$td/clone-himmel"; mkdir -p "$clone/scripts"; : > "$clone/scripts/himmel-update.sh"

got="$( cd "$td" && HIMMEL_REPO="$clone" HOME="$empty_home" run_resolver )"
check "(i) HIMMEL_REPO from arbitrary dir" "$clone" "$got"

gitclone="$td/gitclone"; mkdir -p "$gitclone/scripts"
git init -q "$gitclone"; : > "$gitclone/scripts/himmel-update.sh"
top="$(git -C "$gitclone" rev-parse --show-toplevel)"
got="$( cd "$gitclone" && HOME="$empty_home" run_resolver )"
check "(ii) git-toplevel fallback (HIMMEL_REPO unset)" "$top" "$got"

got="$( cd "$td" && HOME="$empty_home" run_resolver )"
check "(iii) none -> empty (errored)" "" "$got"

canon_home="$td/canon-home"
canon="$canon_home/Documents/github/himmel"; mkdir -p "$canon/scripts"; : > "$canon/scripts/himmel-update.sh"
got="$( cd "$td" && HOME="$canon_home" run_resolver )"
check "(iv) canonical default install path" "$canon" "$got"

bogus="$td/bogus"; mkdir -p "$bogus"
got="$( cd "$gitclone" && HIMMEL_REPO="$bogus" HOME="$empty_home" run_resolver )"
check "(v) stale HIMMEL_REPO -> git-toplevel fallback" "$top" "$got"

repo_root="$(git -C "$here" rev-parse --show-toplevel)"
extract(){ awk '/^REPO="/{f=1} f{print} /cannot locate himmel checkout/{exit}' "$1"; }
for f in \
  "$repo_root/marketplace/plugins/himmel-ops/commands/himmel-update-all.md" \
  "$repo_root/.claude/commands/himmel-update.md" \
  "$repo_root/.claude/commands/himmel-update-all.md"; do
  check "snippet parity: ${f#"$repo_root"/}" "$snippet" "$(extract "$f")"
done

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }

#!/usr/bin/env bash
# repo-harness.sh — disposable test repositories for the builder verification loop,
# and a hard refusal of the production repository as a push target.
# Usage: repo-harness.sh init-local <dir> | reset-local <dir> | validate-target [url-or-slug] | status
set -uo pipefail

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

SENTINEL=".himmel-test-repo"
SEED_TAG="himmel-test-seed"
PROD_SLUGS="yotamleo-org/himmel yotamleo/himmel" # env-literal-ok: the production slugs this guard exists to refuse

# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" || exit 1

die() { local rc="${2:-1}"; echo "test-repo: $1" >&2; exit "$rc"; }
refuse() { echo "test-repo: REFUSED: $1" >&2; exit 2; }

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

normalize() {
  local s
  s=$(lower "$1")
  s="${s#"${s%%[![:space:]]*}"}"; s="${s%"${s##*[![:space:]]}"}"
  s="${s%%\?*}"; s="${s%%#*}"
  case "$s" in
    git@*:*) s="${s#*:}" ;;
    *://*) s="${s#*://}"; s="${s#*@}"; s="${s#*/}" ;;
    *@*/*) s="${s##*@}"; s="${s#*/}" ;;
    github.com/*) s="${s#github.com/}" ;;
  esac
  while [ "${s%/}" != "$s" ]; do s="${s%/}"; done
  s="${s%.git}"
  while [ "${s%/}" != "$s" ]; do s="${s%/}"; done
  printf '%s' "$s"
}

host_ok() {
  local s h
  s=$(lower "$1")
  case "$s" in
    file://*) return 1 ;;
    git@*:*) h="${s#git@}"; h="${h%%:*}" ;;
    *://*) h="${s#*://}"; h="${h%%/*}"; h="${h#*@}"; h="${h%%:*}" ;;
    *@*/*) h="${s##*@}"; h="${h%%/*}" ;;
    *) return 0 ;;
  esac
  [ "$h" = github.com ] || [ "$h" = www.github.com ]
}

abs_path() {
  local d="$1" rest="" b
  while [ ! -d "$d" ]; do b=$(basename "$d"); [ "$b" != .. ] || return 1; rest="/$b$rest"; d=$(dirname "$d"); done
  printf '%s%s' "$(cd "$d" && pwd -P)" "$rest"
}

shown() {
  case "$1" in *[!a-z0-9._/-]*) printf '<redacted>' ;; *) printf '%s' "$1" ;; esac
}

checkout_roots() {
  local d c
  for d in "$HERE" .; do
    c=$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || continue
    (cd "$c/.." 2>/dev/null && pwd -P)
  done
}

inside_primary() {
  local r
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    case "$1/" in "$r"/*) return 0 ;; esac
  done <<EOF
$(checkout_roots)
EOF
  return 1
}

json_get() {
  [ -f "$1" ] || return 0
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$2" 'if (.[$k]|type)=="array" then .[$k][] else (.[$k] // empty) end' "$1" 2>/dev/null
  else
    node -e 'try{const v=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))[process.argv[2]];for(const x of [].concat(v==null?[]:v))console.log(x)}catch(e){}' "$1" "$2"
  fi
}

cfg_file() { printf '%s' "${HIMMEL_TEST_REPOS_JSON:-$HOME/.himmel/test-repos.json}"; }

on_allowlist() {
  local a
  while IFS= read -r a; do
    [ -n "$a" ] && [ "$(normalize "$a")" = "$1" ] && return 0
  done <<EOF
$(json_get "$(cfg_file)" allowlist)
EOF
  return 1
}

cmd_validate() {
  local raw slug owner name
  if [ -n "${1:-}" ]; then raw="$1"
  elif [ -n "${HIMMEL_TEST_GITHUB_REPO:-}" ]; then raw="$HIMMEL_TEST_GITHUB_REPO"
  else raw=$(json_get "$(cfg_file)" github_repo | head -n 1); fi
  raw="${raw#"${raw%%[![:space:]]*}"}"
  [ -n "${raw//[[:space:]]/}" ] || refuse "no test repository given (arg, HIMMEL_TEST_GITHUB_REPO or $(cfg_file))"
  case "$raw" in
    /*|./*|../*|"~"*)
      if [ -d "$raw" ] && inside_primary "$(cd "$raw" && pwd -P)"; then refuse "local path is inside the primary checkout: $raw"; fi
      refuse "a local path is not a GitHub test target: $raw" ;;
  esac
  slug=$(normalize "$raw")
  case " $PROD_SLUGS " in *" $slug "*) refuse "production repository: $(shown "$slug")" ;; esac
  host_ok "$raw" || refuse "not a github.com target: $(shown "$slug")"
  case "$slug" in ""|*[!a-z0-9._/-]*|*/*/*|/*) refuse "malformed slug: $(shown "$slug")" ;; esac
  owner="${slug%%/*}"; name="${slug#*/}"
  { [ "$owner" != "$slug" ] && [ -n "$owner" ] && [ -n "$name" ]; } || refuse "malformed slug (want owner/repo): $(shown "$slug")"
  case "$name" in himmel|.*|*.) refuse "production-looking or malformed repo name: $(shown "$slug")" ;; esac
  case "$name" in
    *test*|*sandbox*) ;;
    *) on_allowlist "$slug" || refuse "not a test repo: name must contain 'test' or 'sandbox', or be on the allowlist: $(shown "$slug")" ;;
  esac
  printf '%s\n' "$slug"
}

is_marked() { [ -f "$1/$SENTINEL" ]; }

seed_bare() {
  local dir="$1" seed
  seed=$(mktemp -d "$(dirname "$dir")/.test-repo-seed.XXXXXX") || return 1 # prim-ok: the seed must sit beside the target so the move stays on one filesystem
  printf 'himmel-test-repo\n' > "$dir/$SENTINEL" || { rm -rf "$seed"; return 1; }
  git init -q --bare -b main "$dir" || { rm -rf "$seed"; return 1; }
  (
    cd "$seed" && git init -q -b main . \
      && printf 'himmel disposable test repository\n' > README.md \
      && printf 'himmel-test-repo\n' > "$SENTINEL" \
      && git add README.md "$SENTINEL" \
      && GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z" git -c user.name=himmel-test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -m "seed" \
      && git -c tag.gpgsign=false tag "$SEED_TAG" \
      && git push -q "$dir" main "$SEED_TAG"
  ) || { rm -rf "$seed"; return 1; }
  rm -rf "$seed"
}

wipe_marked() {
  local dir="$1" e
  is_marked "$dir" || die "refusing: $dir has no $SENTINEL" 2
  [ "$(git --git-dir="$dir" config --bool core.bare 2>/dev/null)" = true ] || die "refusing: $dir is not a bare repo" 2
  for e in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    rm -rf "$e" || die "cannot remove $e" 2
  done
}

reseed() {
  wipe_marked "$1" && { seed_bare "$1" || die "reseeding $1 failed"; }
}

initseed() {
  if [ -n "$(ls -A "$1" 2>/dev/null)" ]; then
    is_marked "$1" || die "refusing: $1 is non-empty and has no $SENTINEL" 2
    wipe_marked "$1" || exit $?
  fi
  seed_bare "$1" || die "seeding $1 failed"
}

cmd_init() {
  local dir="${1:-}" ap
  [ -n "$dir" ] || die "init-local needs <dir>" 2
  ap=$(abs_path "$dir") || die "refusing: cannot resolve $dir (.. through a missing directory)" 2
  if inside_primary "$ap"; then die "refusing: $dir is inside the primary checkout" 2; fi
  mkdir -p "$dir" || die "cannot create $dir"
  dir=$(cd "$dir" && pwd -P)
  with_lock "$dir.reset-lock" initseed "$dir" || exit $?
  printf '%s\n' "$dir"
}

cmd_reset() {
  local dir="${1:-}"
  [ -n "$dir" ] && [ -d "$dir" ] || die "reset-local needs an existing <dir>" 2
  dir=$(cd "$dir" && pwd -P)
  with_lock "$dir.reset-lock" reseed "$dir" || exit $?
  printf '%s\n' "$dir"
}

cmd_status() {
  local slug local_dir
  slug=$(cmd_validate "") || exit $?
  echo "github test repo: $slug"
  local_dir="${HIMMEL_TEST_LOCAL_REPO:-$(json_get "$(cfg_file)" local_repo | head -n 1)}"
  if [ -n "$local_dir" ] && is_marked "$local_dir"; then echo "local test repo: $local_dir"
  else echo "local test repo: (none; run init-local <dir>)"; fi
}

case "${1:-}" in
  init-local) shift; cmd_init "$@" ;;
  reset-local) shift; cmd_reset "$@" ;;
  validate-target) shift; cmd_validate "$@" ;;
  status) cmd_status ;;
  *) die "usage: repo-harness.sh init-local <dir> | reset-local <dir> | validate-target [url-or-slug] | status" 2 ;;
esac

#!/usr/bin/env bash
# Promise: a change that touches Go, the config page, the Arch package, the built program or a lint program runs their checks.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)" || exit 1
# shellcheck source=../lib/prim.sh
. "$here/../lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT
fails=0
is() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: want '$2', got '$3'" >&2; fails=$((fails + 1)); fi; }

mkdir -p "$T/scripts/ci" "$T/scripts/hooks/lib" "$T/scripts/himmel" "$T/.github/workflows" "$T/core/a" "$T/docs" || exit 1
cp "$here/touched.sh" "$here/check-phase-program.sh" "$T/scripts/ci/"
cp "$here/../../.github/workflows/"{core,controlplane,config-ui-e2e}.yml "$T/.github/workflows/"
printf 'export PHASE_PIN_PROGRAM=1\n' > "$T/scripts/hooks/lib/phase-pin.sh"
echo x | tee "$T/core/a/old.go" "$T/docs/page.md" > /dev/null
g() { git -C "$T" -c user.name=t -c user.email=t@example.com "$@"; }
g init -q && g add -A && g commit -qm start || exit 1
start="$(g rev-parse HEAD)"
all="core controlplane config-ui-e2e arch program lint-tools"
after() {
  local what="$1" want="$2" got; shift 2
  (cd "$T" && "$@") || { echo "FAIL - $what: no change was made" >&2; fails=$((fails + 1)); return; }
  g add -A && g commit -qm change
  # shellcheck disable=SC2086
  got="$(cd "$T" && bash scripts/ci/touched.sh HEAD^1 $all | tr '\n' ' ')"
  is "$what" "$want" "${got% }"
  g checkout -q --detach "$start"
}
add() { mkdir -p "$(dirname "$1")" && echo new >> "$1"; }
after 'a page touches none of them' '' add docs/page.md
after 'a new Go file deep in core' 'core=true' add core/b/c/new.go
after 'a deleted Go file' 'core=true' rm core/a/old.go
after 'a Go file moved out of core' 'core=true' mv core/a/old.go docs/old.go
after 'a shell check that the Go tests read' 'core=true' add scripts/hooks/guard.sh
after 'a file listed by its full name, for two of them' 'core=true controlplane=true' add scripts/ci/go-suite-manifest.py
after 'the config page' 'config-ui-e2e=true' add scripts/config-ui/public/app.js
after 'the Arch package' 'arch=true' add packaging/aur/PKGBUILD
after 'the digests of the built program' 'core=true program=true' sh -c 'echo "export PHASE_PIN_PROGRAM=2" > scripts/hooks/lib/phase-pin.sh'
after 'a raised ShellCheck' 'lint-tools=true' add .pre-commit-config.yaml
after 'the rules of ShellCheck in a folder' 'lint-tools=true' add docs/.shellcheckrc
after 'a raised ruff' 'lint-tools=true' add .github/ci-image/requirements-ruff.txt
after 'a raised oxlint' 'lint-tools=true' add scripts/lint/landmines/package.json
after 'another lint script does not' '' add scripts/lint/check-other.sh

refused() { local rc=0; (cd "$T" && bash scripts/ci/touched.sh "${@:2}") > /dev/null 2>&1 || rc=$?; is "$1" 2 "$rc"; }
refused 'an unknown base is no answer' nix core
refused 'an unknown check is no answer' HEAD nix
sed -i.bak '/^    paths:/,/^  workflow_call:/{/^      - /d;}' "$T/.github/workflows/core.yml"
refused 'a workflow that lists no file is no answer' HEAD core

[ "$fails" -eq 0 ] || { echo "$fails failed" >&2; exit 1; }
echo 'all passed'

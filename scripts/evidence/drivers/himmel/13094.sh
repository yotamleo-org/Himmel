#!/usr/bin/env bash
# evidence: with Java, the pinned TLC jar and its env file all in place but no Pele under site/node_modules, setup-statechart.sh --check names the missing renderer and exits non-zero instead of printing "statechart: ready", and the same host reads ready once the pinned Pele is installed.
# verify: fix
# mutate: scripts/machine-setup/setup-statechart.sh::*) echo "pele: no pele pin in $SITE_DIR/package.json" ;;::+2
# not-shown: a real npm ci of Pele 1.13.0 and a real tla2tools jar; java and the jar checksum are stubs and Pele uses a fixture manifest and stub entry point (https://pele.run)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut=scripts/machine-setup/setup-statechart.sh
[ -f "$sut" ] && [ -f scripts/machine-setup/installer-pins.sh ] || { echo "setup: $sut or its pins are absent"; exit 2; }
# shellcheck source=/dev/null
. scripts/machine-setup/installer-pins.sh

w="$(mktemp -d -t ev-13094.XXXXXX)" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bin="$w/bin"; tools="$w/tools"; data="$w/data/himmel/statechart"; site="$w/site"
mkdir -p "$bin" "$tools" "$data/$TLA2TOOLS_VERSION" "$site"
for t in cat chmod cmp cp cut dirname grep head ls mkdir mktemp mv rm sed uname; do
  p="$(command -v "$t")" && ln -s "$p" "$tools/$t"
done
ln -s "$(command -v bash)" "$tools/bash"
printf '#!/bin/sh\nprintf '"'"'openjdk version "21.0.12" 2026-08-18\\n'"'"' >&2\n' > "$bin/java"
# shellcheck disable=SC2016  # the stub body is written literally
printf '#!/bin/sh\nprintf '"'"'%%s  %%s\\n'"'"' "%s" "$1"\n' "$TLA2TOOLS_SHA256" > "$bin/sha256sum"
chmod +x "$bin/java" "$bin/sha256sum"
jdir="$data/$TLA2TOOLS_VERSION"
jar="$jdir/tla2tools.jar"
printf 'fixture-jar\n' > "$jar"
printf "JAVA='%s'\nTLA2TOOLS='%s'\n" "$bin/java" "$jar" > "$data/env"
printf '{\n  "devDependencies": {\n    "pele": "1.13.0"\n  }\n}\n' > "$site/package.json"

check() {
  out="$(env -u JAVA PATH="$bin:$tools" XDG_DATA_HOME="$w/data" HOME="$w/home" HIMMEL_SITE_DIR="$site" bash "$sut" --check 2>&1)"
  rc=$?
}

show() { printf '%s\n' "$out" | grep -E '^(pele|statechart):' | sed "s|$w|<scratch>|g" | cut -c1-160; }

doc() { HOME="$w/home" HIMMEL_SITE_DIR="$site" bash scripts/himmel-doctor.sh --root "$PWD" --only C147 --no-color 2>&1 | grep -E 'C147' | sed "s|$w|<scratch>|g" | cut -c1-160; }

echo "1. Java, the jar and the env are ready, but Pele is not installed in site/node_modules"
check
show
missing_doc="$(doc)"
echo "$missing_doc"
echo "   exit code: $rc"
case "$out" in *"statechart: ready"*) fail "--check printed 'statechart: ready' with no Pele installed" ;; esac
[ "$rc" -ne 0 ] || fail "--check exited 0 with no Pele installed"
case "$out" in *"pele: not installed"*) ;; *) fail "--check did not name the missing Pele" ;; esac

case "$missing_doc" in *"WARN C147-statechart-renderer"*) ;; *) fail "C147 did not warn about missing Pele" ;; esac

echo "2. the pinned Pele installed: the same host reads ready"
mkdir -p "$site/node_modules/pele/dist"
echo 'export function render() {}' > "$site/node_modules/pele/dist/pele.js"
printf '{\n  "name": "pele",\n  "version": "1.13.0"\n}\n' > "$site/node_modules/pele/package.json"
check
show
ready_doc="$(doc)"
echo "$ready_doc"
[ "$rc" -eq 0 ] || fail "--check exited $rc with the pinned Pele installed: $out"
case "$out" in *"statechart: ready"*) ;; *) fail "--check did not report ready with the pinned Pele installed" ;; esac

case "$ready_doc" in *"OK   C147-statechart-renderer"*) ;; *) fail "C147 did not confirm the pinned Pele" ;; esac

echo "3. a Pele at another version than the pin is not ready"
printf '{\n  "name": "pele",\n  "version": "1.10.0"\n}\n' > "$site/node_modules/pele/package.json"
check
show
[ "$rc" -ne 0 ] || fail "--check exited 0 with Pele 1.10.0 against a 1.13.0 pin"
case "$out" in *"statechart: ready"*) fail "--check printed ready with a mismatched Pele" ;; esac

echo 'EVIDENCE-CLAIM holds'

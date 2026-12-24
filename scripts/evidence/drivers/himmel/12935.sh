#!/usr/bin/env bash
# Promise: a CI bash 3.2 gate that dies on one unreachable GNU host blocks every PR, and one that accepts a payload whose hash is not the pinned one lets a bad parser through.
# evidence: with a stubbed curl, check-bash32-parse.sh moves past a dead mirror, refuses a download whose hash is wrong without trying another, refuses when every mirror is dead, and bounds every fetch.
# not-shown: a real fetch and build of bash 3.2.57 (the sandbox has no route to the mirrors; the ci-quick step proves it)
set -u

gate=$PWD/scripts/ci/check-bash32-parse.sh
[ -f "$gate" ] || { echo "EVIDENCE-CLAIM fails: the parse gate is absent at this commit"; exit 1; }
# shellcheck source=../../../lib/prim.sh
. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: cannot load prim.sh"; exit 1; }
d=$(tmpdir) || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$d"' EXIT

mkdir "$d/bin" "$d/repo" || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
git -C "$d/repo" init -q
cat >"$d/bin/curl" <<'EOF'
#!/bin/sh
out=""
prev=""
for a in "$@"; do
    [ "$prev" = -o ] && out=$a
    prev=$a
done
echo "$*" >>"$CURL_LOG"
echo "$*" >>"$CURL_LOG.all"
case " $CURL_DEAD " in *" $a "*) exit 28 ;; esac
echo tampered >"$out"
exit 0
EOF
chmod +x "$d/bin/curl"

v=bash-3.2.57
gp=gnu/bash/$v.tar.gz
fm=https://ftpmirror.gnu.org/$gp
kr=https://mirrors.kernel.org/$gp
gn=https://ftp.gnu.org/$gp

bad=""
run() {
    local name=$1 dead=$2 want=$3 tried=$4 out rc got
    : >"$d/curl.log"
    out=$(cd "$d/repo" && CURL_LOG=$d/curl.log CURL_DEAD=$dead PATH="$d/bin:$PATH" /bin/bash "$gate" --build "$d/$name" 2>&1)
    rc=$?
    got=$(sed 's/.* //' "$d/curl.log" | tr '\n' ' ')
    if [ "$rc" = 2 ] && printf '%s\n' "$out" | grep -qF -- "$want" && [ "$got" = "$tried" ] && [ ! -e "$d/$name/bash-3.2.57.tar.gz" ]; then
        echo "$name: exit $rc, '$want', tried: $got"
    else
        echo "$name: exit $rc, wanted 2 with '$want' after: $tried; got: $got"
        bad="$bad $name"
    fi
}

run dead-first "$fm" "sha256 mismatch for the download from $kr" "$fm $kr "
run all-dead "$fm $kr $gn" "cannot fetch bash-3.2.57 from any mirror" "$fm $kr $gn "
run wrong-hash "" "sha256 mismatch for the download from $fm" "$fm "
unbounded=$(grep -vc -E -- ' --connect-timeout 15 --max-time 60 --retry 2 --retry-max-time 60 -o ' "$d/curl.log.all")
if [ -s "$d/curl.log.all" ] && [ "$unbounded" -eq 0 ]; then
    echo "bounded-fetch: every curl request carried the timeout flags"
else
    echo "bounded-fetch: $unbounded curl request(s) ran without the timeout flags"
    bad="$bad bounded-fetch"
fi

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"

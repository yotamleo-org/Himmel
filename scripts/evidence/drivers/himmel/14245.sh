#!/usr/bin/env bash
# evidence: the one command of a recording on a rented machine records with the Node (https://nodejs.org/dist/) and Bun that main pins, not with the machine's own, and stops before the first side when a download fails or its checksum is wrong
# verify: fix
# mutate: scripts/evidence/compose.mjs::no tool-checksum
# not-shown: a rented machine, the real downloads and a script that opens a database through node:sqlite (https://nodejs.org/api/sqlite.html); stand-ins answer for the machine, the network, the recorder and both tools
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
null=/dev/null
export W="$w" HOME="$w/home" GIT_CONFIG_GLOBAL="$null" GIT_CONFIG_SYSTEM="$null"
fx="$w/fx" kit=scripts/vm/ci-runner
mkdir -p "$HOME" "$w/bin" "$w/dl/node-v7.7.7-linux-x64/bin" "$w/dl/bun-linux-x64" "$fx/scripts/evidence" "$fx/$kit" || fail "no scratch layout"
cp "$src/scripts/evidence/compose.mjs" "$fx/scripts/evidence/" || fail "no composer"

real="$(command -v node)" || fail "no node"
printf '#!/bin/sh\necho v7.7.7\n' >"$w/dl/node-v7.7.7-linux-x64/bin/node"
printf '#!/bin/sh\necho 8.8.8\n' >"$w/dl/bun-linux-x64/bun"
(cd "$w/dl" && python3 -I -m tarfile -c node.tar.xz node-v7.7.7-linux-x64 && python3 -I -m zipfile -c bun.zip bun-linux-x64) || fail "no made-up archives"
sum() { sha256sum <"$w/dl/$1" | cut -c1-64; }
printf 'NODE_VERSION=7.7.7\nNODE_SHA256=%s\nBUN_VERSION=8.8.8\nBUN_SHA256=%s\n' "$(sum node.tar.xz)" "$(sum bun.zip)" >"$fx/$kit/check25-tools.sh"

printf '#!/bin/sh\necho v20.20.2\n' >"$w/bin/node"
printf '#!/bin/sh\necho 1.3.14\n' >"$w/bin/bun"
printf '#!/bin/sh\nexit 0\n' >"$w/bin/sudo"
cat >"$w/bin/curl" <<'SH'
#!/usr/bin/env bash
case "${@: -1}" in */node-*) f=node.tar.xz ;; *) f=bun.zip ;; esac
[ "$FAULT" != "download $f" ] || exit 22
cp "$W/dl/$f" "$3"
[ "$FAULT" != "checksum $f" ] || printf x >>"$3"
SH
chmod +x "$w"/bin/*

cat >"$fx/scripts/evidence/record.sh" <<'SH'
#!/usr/bin/env bash
[ "$1" != --print-header ] || exit 0
echo "recorded with Node $(node --version), Bun $(bun --version)" >>"$W/ran"
: >"$6/side.json"
SH
mkdir -p "$fx/scripts/evidence/drivers/test"
echo 'echo fixture' >"$fx/scripts/evidence/drivers/test/1.sh"
{ git -C "$fx" init -q -b main && git -C "$fx" add -A && git -C "$fx" -c user.name=t -c user.email=t commit -q -m one; } || fail "no fixture repository"
at="$(git -C "$fx" rev-parse HEAD)"
git -C "$fx" update-ref refs/remotes/origin/main "$at"

machine() {
    local data command
    rm -rf "$w/himmel-rec" "$w/ran"
    mkdir -p "$w/himmel-rec/in" "$w/himmel-rec/tool" "$w/himmel-rec/out/before" "$w/himmel-rec/out/after"
    echo '{}' >"$w/himmel-rec/in/pr.json"
    cp -R "$fx" "$w/himmel-rec/repo" || fail "no machine"
    data="$(sha256sum <"$w/himmel-rec/in/pr.json" | cut -c1-64)"
    command="$("$real" "$fx/scripts/evidence/compose.mjs" boat-command --ticket TEST-1 --pr 12 --slug fixture-org/fixture-repo --number 0123456789abcdef0123456789abcdef \
        --base "$at" --head "$at" --main "$at" --data-sha "$data" --script)" || fail "no command"
    out="$(cd "$w" && FAULT="$1" PATH="$w/bin:$PATH" bash -c "$command" 2>&1)"
    rc=$?
    grep '^EVIDENCE-REFUSED' <<<"$out"
    if [ -f "$w/ran" ]; then cat "$w/ran"; else echo "nothing recorded"; fi
    echo "exit $rc"
}

echo "== both downloads as pinned"
machine none
[ "$rc" = 0 ] || fail "the command did not end well"
[ "$(wc -l <"$w/ran")" -eq 2 ] || fail "not both sides were recorded"
[ "$(sort -u "$w/ran")" = "recorded with Node v7.7.7, Bun 8.8.8" ] || fail "the sides were recorded with the machine's own tools"
for tool in node.tar.xz bun.zip; do
    for fault in download checksum; do
        echo "== $fault of $tool goes wrong"
        machine "$fault $tool"
        [ "$rc" != 0 ] && [ ! -e "$w/ran" ] || fail "a side was recorded although the $fault of $tool went wrong"
        case "$out" in *"EVIDENCE-REFUSED tool-$fault ${tool%%.*}"*) ;; *) fail "the reason is not named" ;; esac
    done
done
echo "EVIDENCE-CLAIM holds"

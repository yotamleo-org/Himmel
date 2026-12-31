#!/usr/bin/env bash
# evidence: hooks of one session verified at the same time after main moved them are all allowed; a tampered one, one whose commit left main before the write, and one that sources a file without a pin whose commit left main before its first pin, are denied.
# verify: fix
# mutate: scripts/hooks/hook-integrity.js::if ((anchorTipNow(gitDir, current.anchor_ref) || asked) !== tip) return RECORD_MOVED;
# mutate: scripts/hooks/hook-integrity.js::if ((anchorTipNow(current.git_dir, current.anchor_ref) || asked) !== tip) return RECORD_MOVED;
# not-shown: a pull under live Claude Code sessions (https://docs.claude.com/en/docs/claude-code/hooks), a VM, macOS, twenty first pins at once
set -u

tree=$PWD
for v in $(git rev-parse --local-env-vars); do unset "$v"; done
w="$(mktemp -d "${TMPDIR:?}/ev-10047.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset HIMMEL_HOOK_INTEGRITY_BYPASS_OK HIMMEL_HOOK_INTEGRITY_GIT_TIMEOUT_MS HIMMEL_UPDATE_CHANNEL
export HIMMELCTL_CACHE_DIR="$w/cache"

lib="$tree/scripts/hooks/hook-integrity.js"
[ -f "$lib" ] || { echo "EVIDENCE-CLAIM fails: run this driver from the repository root"; exit 1; }

proj="$w/proj"
mkdir -p "$proj/scripts/hooks" "$w/pins" "$w/bin"
g() { git -C "$proj" -c user.name=ev -c user.email=evidence-driver -c core.hooksPath=/dev/null "$@"; }
hooks() {
    i=1
    while [ "$i" -le 20 ]; do
        printf '#!/bin/sh\n# h%s %s\n' "$i" "$1" >"$proj/scripts/hooks/h$i.sh"
        i=$((i + 1))
    done
}
git -C "$proj" init -q -b main
hooks one; g add -A; g commit -qm one
anchor="$(g rev-parse HEAD)"
pins="$(i=1; sep=; printf '{'; while [ "$i" -le 20 ]; do printf '%s"scripts/hooks/h%s.sh":"%s"' "$sep" "$i" "$(g rev-parse "HEAD:scripts/hooks/h$i.sh")"; sep=,; i=$((i + 1)); done; printf '}')"
hooks two; g commit -qam two
g update-ref refs/remotes/origin/main HEAD
printf '{"anchor_ref":"refs/remotes/origin/main","anchor":"%s","git_dir":"%s","pins":%s}\n' \
    "$anchor" "$proj/.git" "$pins" >"$w/pins/s.json"
printf '# tampered\n' >>"$proj/scripts/hooks/h7.sh"

real="$(command -v git)"
printf '#!/bin/sh\n: >>"%s"\nsleep 0.06\nexec "%s" "$@"\n' "$w/slowed" "$real" >"$w/bin/git"
chmod +x "$w/bin/git"

i=1
while [ "$i" -le 20 ]; do
    # shellcheck disable=SC2016
    PATH="$w/bin:$PATH" CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$w/pins" \
        node -e 'const v = require(process.argv[1]).verifyProjectHookIntegrity(process.argv[2], "s"); console.log(v.ok ? "allowed" : `denied ${v.reason}`);' \
        "$lib" "$proj/scripts/hooks/h$i.sh" >"$w/out.$i" 2>&1 &
    i=$((i + 1))
done
wait

allowed="$(cat "$w"/out.* | grep -c '^allowed$')"
locked="$(cat "$w"/out.* | grep -c 'could not take the record lock')"
tampered="$(cat "$w/out.7")"
echo "20 hooks at once, h7 tampered: allowed=$allowed lock-denied=$locked"
echo "h7: ${tampered//"$w"/scratch}"

printf '{"anchor_ref":"refs/remotes/origin/main","anchor":"%s","git_dir":"%s","pins":%s}\n' \
    "$anchor" "$proj/.git" "$pins" >"$w/pins/r.json"
rewritten="$(g commit-tree "$anchor^{tree}" -m rewritten)"
mkdir "$w/bin2"
printf '#!/bin/sh\ncase "$*" in *--find-object=*) "%s" -C "%s" update-ref refs/remotes/origin/main "%s" && : >"%s" ;; esac\nexec "%s" "$@"\n' \
    "$real" "$proj" "$rewritten" "$w/replaced" "$real" >"$w/bin2/git"
chmod +x "$w/bin2/git"
# shellcheck disable=SC2016
gone="$(PATH="$w/bin2:$PATH" CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$w/pins" \
    node -e 'const v = require(process.argv[1]).verifyProjectHookIntegrity(process.argv[2], "r"); console.log(v.ok ? "allowed" : `denied ${v.reason}`);' \
    "$lib" "$proj/scripts/hooks/h1.sh" 2>&1)"
echo "h1, whose commit left main after the last read: ${gone//"$w"/scratch}"

before="$(g commit-tree "HEAD^{tree}" -m before)"
# shellcheck disable=SC2016
printf '#!/bin/sh\n. "$(dirname "$0")/part.sh"\n' >"$proj/scripts/hooks/user.sh"
printf 'part=1\n' >"$proj/scripts/hooks/part.sh"
g add scripts/hooks/user.sh scripts/hooks/part.sh; g commit -qm three
g update-ref refs/remotes/origin/main HEAD
for session in kept left; do
    printf '{"anchor_ref":"refs/remotes/origin/main","anchor":"%s","git_dir":"%s","pins":{"scripts/hooks/user.sh":"%s"}}\n' \
        "$(g rev-parse HEAD)" "$proj/.git" "$(g rev-parse HEAD:scripts/hooks/user.sh)" >"$w/pins/$session.json"
done
mkdir "$w/bin3"
printf '#!/bin/sh\ncase "$*" in *:scripts/hooks/part.sh*) "%s" -C "%s" update-ref refs/remotes/origin/main "%s" && : >"%s" ;; esac\nexec "%s" "$@"\n' \
    "$real" "$proj" "$before" "$w/left" "$real" >"$w/bin3/git"
chmod +x "$w/bin3/git"
first_pin() {
    # shellcheck disable=SC2016
    PATH="$2$PATH" CLAUDE_PROJECT_DIR="$proj" HIMMEL_HOOK_INTEGRITY_DIR="$w/pins" \
        node -e 'const v = require(process.argv[1]).verifyProjectHookIntegrity(process.argv[2], process.argv[3]); console.log(v.ok ? "allowed" : `denied ${v.reason}`);' \
        "$lib" "$proj/scripts/hooks/user.sh" "$1" 2>&1
}
kept="$(first_pin kept "")"
left="$(first_pin left "$w/bin3:")"
echo "a file without a pin that is on main: ${kept//"$w"/scratch}"
echo "the same file, whose commit left main before its first pin: ${left//"$w"/scratch}"

bad=""
[ -e "$w/slowed" ] || bad="$bad git-was-not-slowed"
[ -e "$w/replaced" ] || bad="$bad main-was-not-rewritten"
[ -e "$w/left" ] || bad="$bad main-was-not-rewritten-before-the-first-pin"
[ "$kept" = allowed ] || bad="$bad a-file-on-main-gets-no-first-pin"
case "$left" in
    allowed) bad="$bad a-file-from-a-commit-that-left-main-gets-a-first-pin" ;;
    denied*'on no commit of the anchor line'*) ;;
    *) bad="$bad part-not-denied-for-its-commit" ;;
esac
case "$gone" in
    allowed) bad="$bad a-hook-from-a-commit-that-left-main-is-allowed" ;;
    denied*'first-parent anchor line'*) ;;
    *) bad="$bad h1-not-denied-for-its-commit" ;;
esac
[ "$allowed" -eq 19 ] || bad="$bad allowed=$allowed"
[ "$locked" -eq 0 ] || bad="$bad lock-denied=$locked"
case "$tampered" in *'first-parent anchor line'*) ;; *) bad="$bad tampered-not-denied-for-its-bytes" ;; esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

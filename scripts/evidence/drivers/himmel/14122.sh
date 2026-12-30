#!/usr/bin/env bash
# evidence: The temp reaper removes a kept suite-list folder, a kept fast-step folder and copied logs that nothing changed for a day, and keeps those changed since.
# verify: fix
# mutate: scripts/tmp-reap.sh::[ -d "$k" ] && [ ! -L "$k" ] && [ ! -L "${k%/*}" ] || continue::+1
# not-shown: macOS, a folder a live process holds open (its suite covers that), and the scheduled run that calls the reaper.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
work="$(mktemp -d "${TMPDIR:?}/ev-14122.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

for var in $(git rev-parse --local-env-vars); do unset "$var"; done
export HOME="$work/home" HIMMEL_TMP_ROOT="$work/disk"
export TMP_REAP_TMP_ROOT="$work/tmp" TMP_REAP_ARCHIVE_ROOT="$work/archive" TMP_REAP_SESSIONS_DIR="$work/sessions"
export TMP_REAP_STATUS_FILE="$work/state/last.json" TMP_REAP_REPO="$work/repo" TMP_REAP_T3_BIN="$work/none"
export TMP_REAP_CRONTAB="$work/none" TMP_REAP_ATQ="$work/none" TMP_REAP_AT="$work/none" TMP_REAP_UID=99998
mkdir -p "$HOME" "$TMP_REAP_TMP_ROOT" "$TMP_REAP_SESSIONS_DIR" "$work/bin" || fail "no fixture folders"
{ printf '#!/bin/sh\necho "[]"\n' >"$work/bin/gh" && chmod +x "$work/bin/gh"; } || fail "no gh stand-in"
export PATH="$work/bin:$PATH"
git init -q "$TMP_REAP_REPO" || fail "no fixture repository"
git -C "$TMP_REAP_REPO" -c user.email=ev -c user.name=ev commit -q --allow-empty -m x || fail "no first commit"

kept=(impacted-suites.idle fast-local/aaaa/idle tree-logs/idle)
fresh=(impacted-suites.fresh tree-logs/fresh)
for d in "${kept[@]}" "${fresh[@]}"; do
    { mkdir -p "$HIMMEL_TMP_ROOT/$d" && echo x >"$HIMMEL_TMP_ROOT/$d/f"; } || fail "cannot build $d"
done
find "$HIMMEL_TMP_ROOT" -mindepth 1 -exec touch -t 200001010000 {} + || fail "cannot age the fixture"
for d in "${fresh[@]}"; do touch "$HIMMEL_TMP_ROOT/$d/f" || fail "cannot refresh $d"; done

export TMP_REAP_GO_FILE="$work/tmp-reap.go" TMP_REAP_MACHINE_ID=test-machine
bash "$root/scripts/tmp-reap.sh" --allow >/dev/null || fail "--allow failed"
bash "$root/scripts/tmp-reap.sh" --apply >"$work/out" 2>&1 || { sed 's/^/   /' "$work/out"; fail "the reaper failed"; }

left=""
for d in "${kept[@]}"; do [ ! -e "$HIMMEL_TMP_ROOT/$d" ] || left="$left $d"; done
[ -z "$left" ] || fail "kept after a day unused:$left"
for d in "${fresh[@]}"; do [ -e "$HIMMEL_TMP_ROOT/$d/f" ] || fail "removed although changed today: $d"; done
echo "EVIDENCE-CLAIM holds"

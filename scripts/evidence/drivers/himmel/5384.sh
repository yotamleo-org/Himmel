#!/usr/bin/env bash
# evidence: a Luna vault upgrade removes a retired script that is unchanged from a listed version, and keeps an edited one, also when git is told not to watch the file.
# mutate: templates/luna-second-brain/scripts/upgrade.sh::retired_ps1_shipped "$rel" && git -C "$VAULT_DIR" rm -q
# not-shown: the shipped list itself (the proof lists a tiny script of its own in its own copy of the upgrade), a live vault, an untracked, linked or unreadable copy, and bash 3.2
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup() { echo "setup: $1"; exit 2; }

src="$PWD"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
w="$(mktemp -d "${TMPDIR:?}/ev-5384.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

shipped() { printf '#!/bin/sh\necho retired\n'; }

vault_upgrade() (
    export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
    t="$w/template"
    v="$w/vault"
    mkdir -p "$HOME" "$t/marketplace/.claude-plugin" "$t/docs" "$v/scripts" || setup "no fixture folders"
    printf '{"metadata":{"version":"1.0.0"}}\n' > "$t/marketplace/.claude-plugin/marketplace.json"
    printf '# guide\n' > "$t/docs/guide.md"
    printf '{"version":"0.9.0"}\n' > "$v/.vault-template.json"

    shipped > "$v/scripts/demo-unchanged"
    { shipped; printf '# local edit\n'; } > "$w/kept"
    cp "$w/kept" "$v/scripts/demo-edited" || setup "no edited script"
    shipped > "$v/scripts/demo-hidden"
    { git init -q "$v" && git -C "$v" add -A && git -C "$v" commit -qm seed; } || setup "no vault commit"
    git -C "$v" update-index --assume-unchanged scripts/demo-hidden || setup "the flag was not set"
    cp "$w/kept" "$v/scripts/demo-hidden" || setup "no hidden edit"

    sum="$(git hash-object --no-filters "$v/scripts/demo-unchanged")" || setup "no sum"
    awk -v sum="$sum" '{ print }
        /^RETIRED_PS1_FILES=\($/ { print "\"scripts/demo-unchanged\" \"scripts/demo-edited\" \"scripts/demo-hidden\"" }
        /^RETIRED_PS1_BLOBS="$/ { print sum }' \
        "$src/templates/luna-second-brain/scripts/upgrade.sh" > "$w/upgrade.sh" || setup "no copy of the upgrade"

    echo "a vault upgrade with one unchanged and two edited retired scripts"
    bash "$w/upgrade.sh" --template-dir "$t" --vault-dir "$v" --yes > "$w/up" 2>&1
    rc=$?
    echo "   exit code $rc"
    [ "$rc" -eq 0 ] || fail "the upgrade does not finish"
    [ ! -e "$v/scripts/demo-unchanged" ] || fail "the unchanged retired script is still there"
    listed="$(git -C "$v" ls-files scripts/demo-unchanged)" || setup "the vault's index cannot be read"
    [ -z "$listed" ] || fail "git still tracks the removed script"
    echo "   the unchanged script is gone"
    cmp -s "$w/kept" "$v/scripts/demo-edited" || fail "an edited script is not kept"
    cmp -s "$w/kept" "$v/scripts/demo-hidden" || fail "an edit git does not watch is not kept"
    grep -q 'scripts/demo-edited .*kept' "$w/up" || fail "the kept script is not named"
    echo "   both edited scripts are kept, and the plan names them"
)

vault_upgrade || exit $?
echo "EVIDENCE-CLAIM holds"

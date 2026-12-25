#!/usr/bin/env bash
# evidence: Luna vault upgrade removes an unmodified retired Windows .ps1 script whose checksum matches a shipped template version, keeps and names a modified one, and docs/luna/end-session-wiki.md marks the vault MCP search as optional.
# not-shown: a live user vault upgrade, all 44 historical revisions at once (exercised via two shipped blobs from git history), and bash 3.2
# mutate: templates/luna-second-brain/scripts/upgrade.sh::[ "$execute" = 1 ] && { remove_retired_file "$rel" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
set -u

upgrade="$PWD/templates/luna-second-brain/scripts/upgrade.sh"
doc="$PWD/docs/luna/end-session-wiki.md"
[ -f "$upgrade" ] || { echo "setup: upgrade.sh is absent"; exit 2; }
[ -f "$doc" ] || { echo "setup: end-session-wiki.md is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }
command -v sha256sum >/dev/null 2>&1 || { echo "setup: sha256sum is absent"; exit 2; }
git -C "$PWD" cat-file -e cf569dc176:templates/luna-second-brain/scripts/upgrade.ps1 2>/dev/null || { echo "setup: historical ps1 commit unreachable"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-5384.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME"

t="$w/template"
v="$w/vault"
mkdir -p "$t/marketplace/.claude-plugin" "$t/docs" "$v/scripts"
printf '{"metadata":{"version":"1.0.0"}}\n' > "$t/marketplace/.claude-plugin/marketplace.json"
printf '# guide\n' > "$t/docs/guide.md"
printf '{"version":"0.9.0"}\n' > "$v/.vault-template.json"

git -C "$PWD" show cf569dc176:templates/luna-second-brain/scripts/upgrade.ps1 > "$v/scripts/upgrade.ps1" || { echo "setup: cannot extract upgrade.ps1"; exit 2; }
git -C "$PWD" show cf569dc176:templates/luna-second-brain/scripts/setup.ps1 > "$v/scripts/setup.ps1" || { echo "setup: cannot extract setup.ps1"; exit 2; }
printf '\n# local modification\n' >> "$v/scripts/setup.ps1"
edited_sha="$(sha256sum "$v/scripts/setup.ps1")" || { echo "setup: sha256sum failed"; exit 2; }
edited_sha="${edited_sha%% *}"
[ -n "$edited_sha" ] || { echo "setup: empty sha256"; exit 2; }

git init -q "$v" || { echo "setup: git init failed"; exit 2; }
{ git -C "$v" add -A && git -C "$v" commit -qm seed; } || { echo "setup: git commit failed"; exit 2; }

bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }

echo "== 1. upgrade vault with unmodified and modified retired .ps1 scripts"
bash "$upgrade" --template-dir "$t" --vault-dir "$v" --yes >"$w/out" 2>&1; rc=$?
check upgrade-rc 0 "$rc"
check unmodified-removed yes "$([ ! -e "$v/scripts/upgrade.ps1" ] && echo yes || echo no)"
ls_rc=0; ls_out="$(git -C "$v" ls-files 'scripts/upgrade.ps1')" || ls_rc=$?
check unmodified-untracked "0|" "$ls_rc|$ls_out"
after_rc=0; after_sha="$(sha256sum "$v/scripts/setup.ps1")" || after_rc=$?
after_sha="${after_sha%% *}"
check modified-kept "0|$edited_sha" "$after_rc|$after_sha"
check modified-named yes "$(grep -q 'scripts/setup.ps1.*local edits' "$w/out" && echo yes || echo no)"

echo "== 2. Luna guide marks obsidian-vault MCP search as optional"
check doc-optional-mcp yes "$(grep -q '^Optional:.*vault.*MCP profile' "$doc" && echo yes || echo no)"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

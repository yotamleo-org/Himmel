#!/usr/bin/env bash
# evidence: a fresh vault setup records the operating manual as merge base, so a later upgrade drops a part the template removed and keeps the adopter's own line.
# not-shown: the whole suite templates/luna-second-brain/scripts/test-upgrade.sh, a vault that has no merge base yet, and macOS (https://git-scm.com/docs/git-merge-file)
# verify: fix
# mutate: templates/luna-second-brain/scripts/setup.sh::|| seed_template_base
set -u

setup() { echo "setup: $1"; exit 2; }
tpl="$PWD/templates/luna-second-brain"
[ -f "$tpl/scripts/setup.sh" ] || setup "the template is absent"
w="$(mktemp -d "${TMPDIR:?}/ev-11711.XXXXXX")" || setup "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$w"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

v="$w/vault" t="$w/template"
mkdir -p "$HOME" "$w/bin" "$v/scripts/lib" "$v/scripts/hooks" "$t/marketplace/.claude-plugin" || setup "no fixture folders"
cp "$tpl/scripts/setup.sh" "$v/scripts/setup.sh"
cp "$tpl/_CLAUDE.md" "$v/_CLAUDE.md" || setup "no operating manual"
printf '#!/usr/bin/env bash\necho t\n' > "$v/scripts/lib/check-user-slug.sh"
printf 'handover_mode() { echo local; }\nhandover_root_ensure() { echo none; }\n' > "$v/scripts/lib/handover-path.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$v/scripts/hooks/install-nostash-hooks.sh"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/pre-commit"
chmod +x "$w/bin/pre-commit"
git init -q "$v" || setup "cannot make the vault"

echo "== setup of a fresh vault"
(cd "$v" && PATH="$w/bin:$PATH" bash scripts/setup.sh > "$w/setup.log" 2>&1) || setup "setup.sh failed"

removed="$(grep -m1 '^## ' "$tpl/_CLAUDE.md")"
[ -n "$removed" ] || setup "no heading in the operating manual"
awk -v r="$removed" '!d && $0 == r { d = 1; next } { print }' "$tpl/_CLAUDE.md" > "$t/_CLAUDE.md"
printf '{"metadata":{"version":"9.0.0"}}\n' > "$t/marketplace/.claude-plugin/marketplace.json"
printf '{"template":"luna-second-brain","version":"0.1.0","upgraded_at":"2026-01-01T00:00:00Z"}\n' > "$v/.vault-template.json"
printf '\nMY-OWN-LINE\n' >> "$v/_CLAUDE.md"

echo "== upgrade to a template that removed one heading"
rc=0
bash "$tpl/scripts/upgrade.sh" --template-dir "$t" --vault-dir "$v" --yes > "$w/upgrade.log" 2>&1 || rc=$?
gone=no
grep -qxF -- "$removed" "$v/_CLAUDE.md" || gone=yes
kept=no
grep -qxF MY-OWN-LINE "$v/_CLAUDE.md" && kept=yes
echo "upgrade code $rc"
echo "heading gone: $gone"
echo "own line kept: $kept"

if [ "$rc $gone $kept" = "0 yes yes" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails: code $rc, gone $gone, kept $kept"
exit 1

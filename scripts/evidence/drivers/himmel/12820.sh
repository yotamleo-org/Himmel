#!/usr/bin/env bash
# evidence: the Luna vault upgrade installs the template copy of a deleted kept file, withholds an older template copy until --take or --take-template takes it, and leaves local override files alone.
# not-shown: himmel-update and the luna-upgrade skill that call upgrade.sh, a real vault (the fixture is a small template and vault), and bash 3.2
# mutate: templates/luna-second-brain/scripts/upgrade.sh::plan_row WRITE "$rel" " (--take: template copy)"; n_write=$((n_write+1))::+1
set -u

upgrade="$PWD/templates/luna-second-brain/scripts/upgrade.sh"
[ -f "$upgrade" ] || { echo "setup: upgrade.sh is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12820.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
export HOME="$w/home" GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
mkdir -p "$HOME"

repo="$w/repo"
t="$repo/template"
v="$w/vault"
mkdir -p "$t/marketplace/.claude-plugin" "$t/docs" "$t/scripts" "$v/scripts"
ver() { printf '{"metadata":{"version":"%s"}}\n' "$1" > "$t/marketplace/.claude-plugin/marketplace.json"; }
commit() { git -C "$repo" add -A && git -C "$repo" commit -qm "$1"; }
up() { bash "$upgrade" --template-dir "$t" --vault-dir "$v" --yes "$@" >"$w/out" 2>&1; rc=$?; }
same() { if cmp -s "$1" "$2"; then echo yes; else echo no; fi; }
bad=""
check() { echo "   $1: $3"; [ "$2" = "$3" ] || bad="$bad $1"; }

ver 1.0.0
printf 'guide v1\n' > "$t/docs/guide.md"
printf 'other v1\n' > "$t/docs/other.md"
printf 'stale v1\n' > "$t/docs/stale.md"
git init -q "$repo" || { echo "setup: no fixture repository"; exit 2; }
commit v1 || { echo "setup: no commit"; exit 2; }
printf '{"version":"0.1.0"}\n' > "$v/.vault-template.json"
up
[ "$rc" -eq 0 ] || { cat "$w/out"; echo "setup: first upgrade failed"; exit 2; } # read-sink-ok: the upgrade's own output on the fixture

echo "== 1. keep a file, delete it, upgrade again"
printf 'my note\n' > "$v/docs/guide.md"
printf 'guide v2\n' > "$t/docs/guide.md"
ver 1.1.0
commit v2
up --keep docs/guide.md
rm -f "$v/docs/guide.md"
ver 1.2.0
commit v3
up
check deleted-kept-rc 0 "$rc"
check deleted-kept-restored yes "$(same "$t/docs/guide.md" "$v/docs/guide.md")"

echo "== 2. a stale template copy, a real edit and local overrides"
printf 'stale v2\n' > "$t/docs/stale.md"
ver 1.3.0
commit v4
cp "$t/docs/stale.md" "$v/docs/stale.md"
printf 'stale v3\n' > "$t/docs/stale.md"
printf 'my other\n' > "$v/docs/other.md"
printf 'other v2\n' > "$t/docs/other.md"
printf 'template stray\n' > "$t/scripts/mine.local.sh"
printf 'my hook\n' > "$v/scripts/mine.local.sh"
ver 1.4.0
commit v5
up
check real-edit-withheld-rc 3 "$rc"
check stale-copy-withheld "stale v2" "$(cat "$v/docs/stale.md")"
check override-untouched "my hook" "$(cat "$v/scripts/mine.local.sh")"

echo "== 3. --take the withheld file"
up --take docs/other.md
check take-rc 3 "$rc"
check take-installs-template yes "$(same "$t/docs/other.md" "$v/docs/other.md")"

echo "== 4. --take-template every remaining withheld file"
up --take-template
check take-template-rc 0 "$rc"
check take-template-installs yes "$(same "$t/docs/stale.md" "$v/docs/stale.md")"
check override-still-untouched "my hook" "$(cat "$v/scripts/mine.local.sh")"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1

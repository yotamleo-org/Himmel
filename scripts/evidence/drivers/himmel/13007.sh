#!/usr/bin/env bash
# evidence: the AUR package's URL and source and the release check name the current upstream repo, and the static package check accepts the install hook's env-literal-ok comment while still refusing a non-echo statement, and no file copied to adopters carries the compliance text.
# verify: fix
# mutate: scripts/lib/release-check.sh:6
# not-shown: a real makepkg build or pacman install (needs an Arch host), a fetch from the live release, and the critic panel's own behaviour in the same branch (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
slug=yotamleo-org/Himmel # env-literal-ok: the official upstream is what this evidence asserts

# shellcheck disable=SC1091,SC2154  # the sourced PKGBUILD defines url and source
urls="$( . packaging/aur/PKGBUILD && printf '%s\n' "$url/" "${source[@]}" )"
named="$(grep -c "^https://github\.com/$slug/" <<<"$urls")"
echo "package url and source naming $slug: $named of 2"
[ "$named" = 2 ] || fail "the package does not point at $slug"

# shellcheck disable=SC1091
page="$( . scripts/lib/release-check.sh && printf '%s' "$HIMMEL_RELEASES_PAGE" )"
said=no
[ "$page" != "https://github.com/$slug/releases" ] || said=yes
echo "release check page names $slug: $said"
[ "$said" = yes ] || fail "the release check does not point at $slug"

echo "1. static check on the shipped package"
bash packaging/aur/test-pkgbuild.sh --static || fail "the static package check refused the shipped package"

echo "2. control: a copy whose install hook runs a command"
tmp="$(mktemp -d -t ev13007.XXXXXX)" || fail "no scratch" # prim-ok: the driver runs alone in the recorder sandbox
mkdir -p "$tmp/packaging/aur" || fail "no scratch"
cp packaging/aur/PKGBUILD packaging/aur/himmel.install packaging/aur/test-pkgbuild.sh "$tmp/packaging/aur/" || fail "copy failed"
cp VERSION "$tmp/" || fail "copy failed"
printf 'post_remove() {\n  touch planted\n}\n' >> "$tmp/packaging/aur/himmel.install"
out="$(bash "$tmp/packaging/aur/test-pkgbuild.sh" --static 2>&1)"
rc=$?
rm -rf "$tmp"
grep -F 'non-echo statement' <<<"$out"
{ [ "$rc" = 1 ] && grep -qF 'FAIL  install hooks carry a non-echo statement' <<<"$out"; } || fail "a non-echo install hook statement was not refused"

echo "3. files copied to adopters"
residual=' scripts/handover/critics.json scripts/hooks/check-worktree-isolation.sh scripts/lib/coderabbit-trigger-ledger.sh scripts/handover/merge-on-green.sh '
operator_literals() {
  local f n=0
  while read -r f _; do
    [ -n "$f" ] || continue
    n=$((n+1))
    [ -f "$1/$f" ] || continue
    grep -qE '"_compliance"|operator-authorized' "$1/$f" && echo "$f carries the compliance ruling"
    case "$residual" in
      *" $f "*) ;;
      *) grep -qi "${slug%/*}" "$1/$f" && echo "$f names the organization" ;;
    esac
  done < <(awk '/^PORTABLE_FILES=\(/{on=1; next} on && /^\)/{exit} on{sub(/#.*/, ""); gsub(/["\047]/, ""); print}' "$1/scripts/adopt.sh")
  [ "$n" -gt 0 ] || echo "scripts/adopt.sh lists no file"
}
found="$(operator_literals .)"
[ -z "$found" ] || fail "$found"
tmp="$(mktemp -d -t ev13007.XXXXXX)" || fail "no scratch" # prim-ok: the driver runs alone in the recorder sandbox
mkdir -p "$tmp/scripts/cr" || fail "no scratch"
printf 'PORTABLE_FILES=(\n  scripts/cr/a.json\n)\n' > "$tmp/scripts/adopt.sh"
printf '{ "_compliance": "planted" }\n' > "$tmp/scripts/cr/a.json"
found="$(operator_literals "$tmp")"
rm -rf "$tmp"
[ "$found" = "scripts/cr/a.json carries the compliance ruling" ] || fail "planted compliance text was not found"
echo "no compliance text in a copied file, and planted text is found"

echo "EVIDENCE-CLAIM holds"

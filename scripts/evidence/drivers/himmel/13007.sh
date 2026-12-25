#!/usr/bin/env bash
# evidence: the AUR package's URL and source and the release check name the current upstream repo, and the static package check accepts the install hook's env-literal-ok comment while still refusing a non-echo statement.
# verify: fix
# mutate: scripts/lib/release-check.sh:37
# not-shown: a real makepkg build or pacman install (needs an Arch host), a fetch from the live release, and the critic panel change in the same branch (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
slug=yotamleo-org/Himmel # env-literal-ok: the official upstream is what this evidence asserts

# shellcheck disable=SC1091,SC2154  # the sourced PKGBUILD defines url and source
urls="$( . packaging/aur/PKGBUILD && printf '%s\n' "$url/" "${source[@]}" )"
echo "package url and source, as host owner repo:"
cut -d/ -f3-5 <<<"$urls" | tr / ' '
[ "$(grep -c "^https://github\.com/$slug/" <<<"$urls")" = 2 ] || fail "the package does not point at $slug"

# shellcheck disable=SC1091
page="$( . scripts/lib/release-check.sh && printf '%s' "$HIMMEL_RELEASES_PAGE" )"
echo "release check page: $page"
[ "$page" = "https://github.com/$slug/releases" ] || fail "the release check does not point at $slug"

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

echo "EVIDENCE-CLAIM holds"

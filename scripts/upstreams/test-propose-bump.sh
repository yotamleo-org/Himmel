#!/usr/bin/env bash
# Promise: an outdated skill would wait unseen in a list, or its update would go in without anybody knowing what to read.
# Usage: bash scripts/upstreams/test-propose-bump.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=scripts/lib/prim.sh
. "$here/../lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
bad=0
say() { if [ "$1" = 0 ]; then echo "PASS $2"; else echo "FAIL $2"; bad=1; fi; }
old=1111111111aaaaaaaaaabbbbbbbbbbcccccccccc new=2222222222ddddddddddeeeeeeeeeeffffffffff
kept=3333333333aaaaaaaaaabbbbbbbbbbcccccccccc

mkdir -p "$t/bin" "$t/out" "$t/repo/marketplace/.claude-plugin" "$t/repo/scripts/upstreams" "$t/repo/docs" && cd "$t/repo" && git init -q -b main && git init -q --bare "$t/origin.git" || exit 2
git config user.name t && git config user.email t@example.com && git remote add origin "$t/origin.git" || exit 2
cat > "$t/bin/gh" <<FAKE
#!/usr/bin/env bash
case "\$1 \$2" in
    'api repos/maker/skill/commits/2222222' | 'api repos/maker/second/commits/2222222') echo $new ;;
    'api repos/maker/skill/compare/$old...$new' | 'api repos/maker/second/compare/$old...$new') printf '%s\n' 'modified: skills/one/SKILL.md' 'added: ~~~ Closes #1' ;;
    'pr list') cat "$t/prs" ;;
    'pr create') [ ! -e "$t/refuse" ] || exit 1; echo "\$*" >> "$t/created" ;;
    *) exit 1 ;;
esac
FAKE
chmod +x "$t/bin/gh"
cat > marketplace/.claude-plugin/marketplace.json <<JSON
{"plugins": [
  {"name": "one-skill", "description": "pinned to ${old:0:12}", "source": {"source": "url", "url": "https://github.com/maker/skill.git", "sha": "$old"}},
  {"name": "other", "source": {"source": "url", "url": "https://github.com/maker/other.git", "sha": "$kept"}},
  {"name": "ours", "source": "./plugins/ours"}
]}
JSON
printf '{"second": {"upstream_repo": "maker/second", "track": "head", "ref": "%s"}}\n' "$old" > scripts/plugin-upstreams.json
printf '{"holds": [{"eco": "plugin", "key": "one-skill", "current": "%s", "latest_reviewed": "%s", "reason": "it sent files away"}]}\n' "$old" "$kept" > scripts/upstreams/pin-holds.json
printf '| one-skill | %s |\n| other | %s |\n' "$old" "$kept" > docs/credits.md
printf '| one-skill | sha %s |\n' "${old:0:10}" > docs/catalog.md
git add -A && git commit -qm 'docs(x): [ABC-7] start' && git push -q origin main && git fetch -q origin || exit 2
bump() { PATH="$t/bin:$PATH" PROPOSE_ROOT="$t/repo" bash "$here/propose-bump.sh" "$@"; }
again() { git switch -q --discard-changes main; }

cat > "$t/issue" <<'MD'
### Needs update (4)

| Name | Kind | Current pin | Target | Action |
|---|---|---|---|---|
| one-skill | upstream pin | 1111111 | 2222222 | bump the marketplace.json sha pin to 2222222 |
| $(touch x) | upstream pin | 1111111 | 2222222 | made up |
| owner/repo | fork: UNREGISTERED | - | - | add a row |
| owner/fork@main | fork-behind | behind=8 ahead=2 | up/fork@main | auto-sync |
MD
bump rows < "$t/issue" | cmp -s - <(printf 'one-skill\t1111111\t2222222\n'); say $? "only a row that a commit number repairs is taken"

bump write one-skill 1111111 2222222 "$t/body"; say $? "an outdated skill is changed"
! git grep -q "${old:0:10}" -- marketplace docs && [ "$(git grep -l "${new:0:10}" -- marketplace docs | wc -l)" -eq 3 ]; say $? "its number moves in every file, the short forms too"
git grep -q "$kept" -- docs/credits.md && git diff --quiet -- scripts/upstreams/pin-holds.json; say $? "another skill and the list of held versions stay"
grep -qF "https://github.com/maker/skill/compare/$old...$new" "$t/body" && grep -qF 'skills/one/SKILL.md' "$t/body" && grep -qF 'it sent files away' "$t/body" && [ "$(grep -c "^~~~" "$t/body")" -eq 2 ] && grep -q "Closes #1" < <(sed -n "/^~~~text/,/^~~~$/p" "$t/body"); say $? "the text names what to read and why it was held; a file name of the maker stays plain text"
bump write one-skill 1111111 2222222 "$t/body"; rc=$?; [ "$rc" = 1 ] && git grep -q "$new" -- marketplace; say $? "a skill that is current already changes nothing"

again
bump write second 1111111 2222222 "$t/body" && grep -q "$new" scripts/plugin-upstreams.json; say $? "a skill that is only listed is changed there"
again
for row in 'ours 1111111 2222222' 'missing 1111111 2222222' 'one-skill 4444444 2222222' 'one-skill 1111111 5555555'; do
    read -r name current target <<< "$row"
    bump write "$name" "$current" "$target" "$t/body" 2> "$t/refusal"; rc=$?; [ "$rc" = 2 ] && [ -s "$t/refusal" ] && git diff --quiet; say $? "refused without a change: $row"
done

printf 'one-skill\t1111111\t2222222\nmissing\t1111111\t2222222\nsecond\t1111111\t2222222\n' > "$t/rows"
: > "$t/prs"; : > "$t/created"
bump open "$t/out" < "$t/rows" > "$t/log" 2>&1; rc=$?; [ "$rc" = 1 ] && [ "$(wc -l < "$t/created")" -eq 2 ] && grep -q chore/update-second-2222222 "$t/created"; say $? "one pull request for each outdated skill; a row that fails is an error and stops no other"
grep -qF -- '--head chore/update-one-skill-2222222 --title chore(deps): [ABC-7] one-skill moves to 2222222' "$t/created"; say $? "its title names the skill, the version and a ticket"
[ "$(git -C "$t/origin.git" diff --name-only main chore/update-second-2222222)" = "$(printf '%s\n' docs/catalog.md docs/credits.md marketplace/.claude-plugin/marketplace.json scripts/plugin-upstreams.json)" ] && [ "$(git -C "$t/origin.git" rev-list --count main..chore/update-second-2222222)" = 1 ]; say $? "each starts from main and holds its own change"

while IFS='=' read -r prs want what; do
    printf '%b' "$prs" > "$t/prs"; : > "$t/created"
    git push -q origin --delete chore/update-one-skill-2222222 2> "$t/refusal"
    printf 'one-skill\t1111111\t2222222\n' | bump open "$t/out" > "$t/log" 2>&1; rc=$?; [ "$rc" = 0 ] && [ "$(wc -l < "$t/created")" -eq "$want" ]; say $? "$what"
done <<'CASES'
chore/update-one-skill-9999999\tOPEN\n=0=an open proposal stays as its reader knows it
chore/update-one-skill-2222222\tCLOSED\n=0=a version somebody closed is not proposed again
chore/update-one-skill-9999999\tMERGED\n=1=the next version is proposed once the earlier one is in
chore/update-one-skill-two-9999999\tOPEN\n=1=a skill with a longer name does not stand in the way
CASES
: > "$t/prs"; : > "$t/refuse"; git push -q origin --delete chore/update-one-skill-2222222
printf 'one-skill\t1111111\t2222222\n' | bump open "$t/out" > "$t/log" 2>&1; rc=$?; [ "$rc" = 1 ] && [ -z "$(git ls-remote origin 'refs/heads/chore/update-one-skill-*')" ]; say $? "when GitHub refuses the pull request, its branch goes too, so the next night can try again"
exit "$bad"

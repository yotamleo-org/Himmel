#!/usr/bin/env bash
# evidence: a GitHub read goes to the read token of another account than the main token's, REST and GraphQL alike, and whose a token is gets asked once.
# verify: fix
# mutate: scripts/lib/gh-read.sh::_ghr_main_and_class() {::+14
# not-shown: the real accounts and their counts (gh is a stub and the tokens are made up); which count falls on a station is looked at after the merge (https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-14238.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/q" "$w/bin" "$w/cfg" || fail "no scratch directory"
unset GH_TOKEN GITHUB_TOKEN GH_READ_OFF
export HIMMEL_SECRETS_KEYRING=off
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
who="${GH_TOKEN:-main}"
if [ "$*" = "api -i user" ]; then
    echo "$who" >> "$EV_DIR/asked"
    case "$who" in main|one) id=1 ;; *) id=2 ;; esac
    printf 'HTTP/2.0 200 OK\r\n\r\n{"login":"u","id":%s}\n' "$id"
else
    echo "$who" >> "$EV_DIR/read"
fi
STUB
chmod +x "$w/bin/gh"
export EV_DIR="$w" HIMMEL_QUOTA_DIR="$w/q" GH_CONFIG_DIR="$w/cfg" PATH="$w/bin:$PATH"
: > "$w/asked"
name="himmel_github_token_vm"
export "${name}2=one" "$name=two"

for shape in "run view 5" "pr view 5"; do
    # shellcheck disable=SC2086  # the shape is a word list on purpose
    bash "$repo/scripts/lib/gh-read.sh" $shape || fail "the read '$shape' did not run"
done
got="$(tr '\n' ' ' < "$w/read")"
asked="$(sort "$w/asked" | tr '\n' ' ')"
echo "the reads went to: $got(want two two)"
echo "the account was asked of: $asked(want each once)"
[ "$got" = "two two " ] || fail "a read went to a token on the main token's account"
[ "$asked" = "main one two " ] || fail "the account was not asked once per token"
echo "EVIDENCE-CLAIM holds"

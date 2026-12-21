#!/usr/bin/env bash
# Promise: an agent session cannot approve or revoke a secret helper, a helper whose script bytes, link or mode changed after approval never runs, and a helper that runs receives only the keys approved for it.
# Fake key names and values only; every row runs against a stub keyring and a scratch registry.
# shellcheck disable=SC2030,SC2031
set -uo pipefail

HS="$(cd "$(dirname "$0")" && pwd)/himmel-secrets"
FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 — expected '$2', got '$3'"; FAILED=$((FAILED + 1)); fi
}

. "$(dirname "$0")/himmel-tmp.sh"
TMP=$(himmel_tmp_mkdir test-himmel-secrets-helpers) || exit 1
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=fixtures/keyring-stub.sh
. "$(dirname "$0")/fixtures/keyring-stub.sh"
export HIMMEL_CONFIG_DIR="$TMP/conf"
export HIMMEL_SECRETS_KEYRING=off
export HIMMEL_APPROVED_HELPERS_FILE="$TMP/reg/approved-helpers.json"
REG="$HIMMEL_APPROVED_HELPERS_FILE"

UNSET=(-u CLAUDECODE -u AI_AGENT -u CLAUDE_PID -u HIMMEL_CONSOLE_LEG)
for _v in $(compgen -v CLAUDE_CODE_); do UNSET[${#UNSET[@]}]=-u; UNSET[${#UNSET[@]}]=$_v; done
op() { env "${UNSET[@]}" "$HS" "$@"; }
agent() { env CLAUDECODE=1 "$HS" "$@"; }
rc() { "$@" >/dev/null 2>&1; echo "rc=$?" | sed 's/rc=[1-9][0-9]*/rc=nonzero/'; }
ran() { [ -e "$OUT" ] && echo ran || echo absent; }
present() { [ -e "$REG" ] && echo present || echo absent; }

export FAKE_KEY_A=fake-value-a-7c1 FAKE_KEY_B=fake-value-b-7c1 FAKE_KEY_C=fake-value-c-7c1
OUT="$TMP/helper.out"
HP="$TMP/bin/helper-one"
mkdir -p "$TMP/bin"
mkhelper() {
    rm -f "$1"
    cat >"$1" <<'SH'
#!/usr/bin/env bash
printf 'A=%s\nB=%s\nC=%s\nargs=%s\n' "${FAKE_KEY_A:-}" "${FAKE_KEY_B:-}" "${FAKE_KEY_C:-}" "${*:2}" >"$1"
SH
    chmod 755 "$1"
}
fresh() { rm -rf "$TMP/reg" "$OUT"; mkhelper "$HP"; }
fresh

assert_eq "H1 approve-helper succeeds in an operator shell" "rc=0" "$(rc op approve-helper h1 "$HP" --keys FAKE_KEY_A,FAKE_KEY_B)"
assert_eq "H1 registry is mode 600" "600" "$(stat -c %a "$REG" 2>/dev/null || stat -f %Lp "$REG")"
assert_eq "H1 registry records schema 1, the keys and a sha256" "1|FAKE_KEY_A,FAKE_KEY_B|64" "$(node -e 'const r=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const h=r.helpers.h1;console.log([r.schema,h.keys.join(","),h.sha256.length].join("|"))' "$REG")"
got=$(op list-helpers 2>&1)
assert_eq "H2 list-helpers names the helper, its keys and a sha prefix" "1" "$(printf '%s' "$got" | grep -c "h1.*FAKE_KEY_A,FAKE_KEY_B")"
assert_eq "H2 list-helpers prints no secret value" "0" "$(printf '%s' "$got" | grep -c 'fake-value')"
assert_eq "H2 list-helpers --json parses" "h1" "$(op list-helpers --json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s)[0].name))')"
got=$(agent run-helper h1 -- "$OUT" one two 2>&1; echo "rc=$?")
assert_eq "H3 run-helper (agent session) runs the approved helper" "rc=0" "$(printf '%s' "$got" | grep rc=)"
assert_eq "H3 run-helper prints no secret value" "0" "$(printf '%s' "$got" | grep -c 'fake-value')"
assert_eq "H3 the helper got A and B, not C, and the forwarded args" "A=fake-value-a-7c1|B=fake-value-b-7c1|C=|args=one two" "$(tr '\n' '|' <"$OUT" | sed 's/|$//')"

mkdir -p "$TMP/stub"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" >>"%s/env-argv"\nexec /usr/bin/env "$@"\n' "$TMP" >"$TMP/stub/env"
chmod 755 "$TMP/stub/env"
rm -f "$OUT" "$TMP/env-argv"
got=$(PATH="$TMP/stub:$PATH" agent run-helper h1 -- "$OUT" 2>&1; echo "rc=$?")
assert_eq "H3b run-helper still runs with the stub env in front" "rc=0" "$(printf '%s' "$got" | grep rc=)"
assert_eq "H3b the stub env was used" "1" "$([ -s "$TMP/env-argv" ] && echo 1 || echo 0)"
assert_eq "H3b no secret value is ever in the env command line" "0" "$(grep -c 'fake-value' "$TMP/env-argv")"
assert_eq "H3b the helper still got its approved values" "A=fake-value-a-7c1|B=fake-value-b-7c1|C=|args=" "$(tr '\n' '|' <"$OUT" | sed 's/|$//')"

printf '# tampered\n' >>"$HP"
rm -f "$OUT"
assert_eq "H4 a modified script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H4 a refused tampered helper never ran" "absent" "$(ran)"
assert_eq "H4 the refusal names the hash mismatch" "1" "$(agent run-helper h1 -- "$OUT" 2>&1 | grep -c 'sha256')"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
cp "$HP" "$TMP/bin/real-copy"
rm -f "$HP"; ln -s "$TMP/bin/real-copy" "$HP"
assert_eq "H5 a script swapped for a symlink with identical bytes is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H5 the swapped helper never ran" "absent" "$(ran)"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
chmod g+w "$HP"
assert_eq "H6 a group-writable script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod g-w,o+w "$HP"
assert_eq "H6 a world-writable script is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod 755 "$HP"
assert_eq "H6 restored to 755 it runs again" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A --ttl 1h >/dev/null 2>&1
assert_eq "H7 a helper inside its ttl runs" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H7 expiresAt is recorded" "1" "$(grep -c expiresAt "$REG")"
sed 's/"expiresAt": *"[^"]*"/"expiresAt":"2001-01-01T00:00:00.000Z"/' "$REG" >"$REG.new" && chmod 600 "$REG.new" && mv "$REG.new" "$REG"
rm -f "$OUT"
assert_eq "H7 an expired helper is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H7 an expired helper never ran" "absent" "$(ran)"
assert_eq "H7 a bad ttl is refused" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A --ttl soon)"
assert_eq "H7 an empty ttl is refused, not a permanent approval" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A --ttl '')"
mkdir -p "$TMP/globdir" && : > "$TMP/globdir/FAKE_KEY_A"
assert_eq "H7 a glob in --keys that matches a valid name is refused" "rc=nonzero" "$(cd "$TMP/globdir" && rc op approve-helper h2 "$HP" --keys 'FAKE_KEY_*')"

assert_eq "H8 an unknown helper is refused" "rc=nonzero" "$(rc agent run-helper nope -- "$OUT")"

fresh
assert_eq "H9 an agent session cannot approve a helper" "rc=nonzero" "$(rc agent approve-helper h1 "$HP" --keys FAKE_KEY_A)"
assert_eq "H9 the refused approval wrote no registry" "absent" "$(present)"
assert_eq "H9 the refusal says operator" "1" "$(agent approve-helper h1 "$HP" --keys FAKE_KEY_A 2>&1 | grep -ci 'operator')"
assert_eq "H9 a Claude Code session marker also refuses" "rc=nonzero" "$(rc env "${UNSET[@]}" CLAUDE_CODE_SESSION_ID=abc "$HS" approve-helper h1 "$HP" --keys FAKE_KEY_A)"
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
assert_eq "H9 an agent session cannot revoke a helper" "rc=nonzero" "$(rc agent revoke-helper h1)"
assert_eq "H9 the helper survived the refused revoke" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
cp "$REG" "$TMP/reg.good"
printf '{not json' >"$REG"
assert_eq "H10 a corrupt registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H10 a corrupt registry refuses list-helpers" "rc=nonzero" "$(rc op list-helpers)"
assert_eq "H10 a corrupt registry refuses approve-helper" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
cp "$TMP/reg.good" "$REG"; chmod 660 "$REG"
assert_eq "H10 a group-writable registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
chmod 600 "$REG"
mv "$REG" "$TMP/reg.real"; ln -s "$TMP/reg.real" "$REG"
assert_eq "H10 a symlinked registry refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H10 a symlinked registry refuses approve-helper" "rc=nonzero" "$(rc op approve-helper h2 "$HP" --keys FAKE_KEY_A)"
rm -f "$REG"; mkdir "$REG"
assert_eq "H10 a registry that is a directory refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
rmdir "$REG"
cp "$TMP/reg.good" "$REG"; chmod 600 "$REG"
assert_eq "H10 the restored registry works" "rc=0" "$(rc agent run-helper h1 -- "$OUT")"
node -e 'const f=process.argv[1];const r=JSON.parse(require("fs").readFileSync(f,"utf8"));r.helpers.h1.keys=["bad-name"];require("fs").writeFileSync(f,JSON.stringify(r),{mode:0o600})' "$REG"
assert_eq "H10 a registry entry with an invalid key name refuses run-helper" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A >/dev/null 2>&1
assert_eq "H11 revoke-helper succeeds in an operator shell" "rc=0" "$(rc op revoke-helper h1)"
assert_eq "H11 a revoked helper is refused" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H11 revoking an unknown helper exits non-zero" "rc=nonzero" "$(rc op revoke-helper h1)"
assert_eq "H11 the registry keeps no entry" "0" "$(grep -c '"h1"' "$REG")"

fresh
for bad in 'a b' 'a/b' '' "$(printf 'x%.0s' $(seq 1 65))"; do
    assert_eq "H12 name '${bad:0:12}' is refused" "rc=nonzero" "$(rc op approve-helper "$bad" "$HP" --keys FAKE_KEY_A)"
done
for bad in '' 'a-b' '1A' 'A,,B' 'A B'; do
    assert_eq "H12 keys '$bad' are refused" "rc=nonzero" "$(rc op approve-helper h1 "$HP" --keys "$bad")"
done
assert_eq "H12 missing --keys is refused" "rc=nonzero" "$(rc op approve-helper h1 "$HP")"
assert_eq "H12 a missing script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/absent" --keys FAKE_KEY_A)"
ln -s "$HP" "$TMP/bin/link"
assert_eq "H12 a symlink script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/link" --keys FAKE_KEY_A)"
cp "$HP" "$TMP/bin/noexec"; chmod 644 "$TMP/bin/noexec"
assert_eq "H12 a non-executable script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/noexec" --keys FAKE_KEY_A)"
cp "$HP" "$TMP/bin/ww"; chmod 757 "$TMP/bin/ww"
assert_eq "H12 a world-writable script is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin/ww" --keys FAKE_KEY_A)"
assert_eq "H12 a directory is refused" "rc=nonzero" "$(rc op approve-helper h1 "$TMP/bin" --keys FAKE_KEY_A)"
assert_eq "H12 no refused approval wrote a registry" "absent" "$(present)"

fresh
op approve-helper h1 "$HP" --keys FAKE_KEY_A,FAKE_KEY_ABSENT >/dev/null 2>&1
assert_eq "H13 a key with no value refuses the run" "rc=nonzero" "$(rc agent run-helper h1 -- "$OUT")"
assert_eq "H13 the helper did not start" "absent" "$(ran)"

echo
[ "$FAILED" -eq 0 ] && echo "all helper rows passed" || echo "$FAILED helper row(s) failed"
[ "$FAILED" -eq 0 ]

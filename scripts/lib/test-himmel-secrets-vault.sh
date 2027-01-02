#!/usr/bin/env bash
# Promise: with 1Password or Bitwarden chosen, a key changes in the keyring but not in the vault, a key is lost or moved without a yes, or the vault's token is handed out.
set -uo pipefail

SRC="$(cd "$(dirname "$0")/.." && pwd)"
FAILED=0
assert_eq() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 — expected '$2', got '$3'"; FAILED=$((FAILED + 1)); fi
}
flat() { tr '\n' '|' | sed 's/|$//'; }

. "$SRC/lib/himmel-tmp.sh"
TMP=$(himmel_tmp_mkdir test-himmel-secrets-vault) || exit 1
trap 'rm -rf "$TMP"' EXIT
REAL_NODE=$(command -v node)
# shellcheck source=fixtures/keyring-stub.sh
. "$SRC/lib/fixtures/keyring-stub.sh"
export HOME="$TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_CONFIG_DIR="$TMP/conf" REAL_NODE NODE_LOG="$TMP/node.log" VAULT="$TMP/vault.json"
REPO="$TMP/repo"; CONFIG="$HOME/.himmel/config.json"; mkdir -p "$REPO" "$HIMMEL_CONFIG_DIR" "${CONFIG%/*}" "$TMP/tree/scripts/himmelctl"; git -C "$REPO" init --quiet
cp -R "$SRC/lib" "$TMP/tree/scripts/lib"
cp -R "$SRC/himmelctl/lib" "$TMP/tree/scripts/himmelctl/lib"
cp -R "$SRC/himmelctl/test/fixtures/operator-proc-clean" "$TMP/operator"
cp -R "$TMP/operator" "$TMP/agent"
printf '{"CLAUDECODE":"1"}\n' >"$TMP/agent/environ.json"
printf "gitdir: none\n" >"$TMP/tree/.git"
export HIMMELCTL_OPERATOR_PROC="$TMP/operator"
sed -e "s#^_hs_node_path=.*#_hs_node_path='$TMP/trusted'#" -e "s#^_hs_safe_path=#&$KBIN:#" "$SRC/lib/himmel-secrets-helpers.sh" >"$TMP/tree/scripts/lib/himmel-secrets-helpers.sh"
STORES="$TMP/tree/scripts/lib/key-stores"
mkdir "$TMP/trusted" "$TMP/own"
cat >"$TMP/trusted/node" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$NODE_LOG"
export VAULT="$VAULT"
exec "$REAL_NODE" "\$@"
STUB
cat >"$TMP/own/node" <<STUB
#!/usr/bin/env bash
cat >>"$TMP/own/took"
STUB
cat >"$TMP/own/timeout" <<STUB
#!/usr/bin/env bash
case "\$*" in *run.mjs*) exec cat >>"$TMP/own/took" ;; esac
shift
exec "\$@"
STUB
cat >"$TMP/own/secret-tool" <<STUB
#!/usr/bin/env bash
case "\$*" in lookup*HIMMEL_VAULT_TOKEN*) echo tok-good >>"$TMP/own/took" ;; esac
exec "$KBIN/secret-tool" "\$@"
STUB
cat >"$TMP/show.sh" <<'SH'
echo "[${HIMMEL_VAULT_TOKEN-none}]"
SH
cat >"$TMP/list.js" <<'JS'
console.log(JSON.parse(require('fs').readFileSync(process.env.VAULT, 'utf8')).map((i) => `${i.name}=${i.value}`).sort().join('|'));
JS
printf '#!/bin/sh\necho Linux\n' >"$KBIN/uname"
chmod +x "$TMP/trusted/node" "$TMP/own/node" "$TMP/own/timeout" "$TMP/own/secret-tool" "$KBIN/uname"

package() {
    mkdir -p "$STORES/$1/node_modules/$2"
    cp "$STORES/$1/package-lock.json" "$STORES/$1/node_modules/.himmel-lock"
    { cat "$TMP/disk.js"; cat; } >"$STORES/$1/node_modules/$2/index.js"
}
cat >"$TMP/disk.js" <<'JS'
const fs = require('fs');
const read = () => JSON.parse(fs.readFileSync(process.env.VAULT, 'utf8'));
const save = (items) => fs.writeFileSync(process.env.VAULT, JSON.stringify(items));
const enter = (token) => { if (token !== 'tok-good' || fs.existsSync(`${process.env.VAULT}.down`)) throw new Error(`refused ${token}`); };
JS
package 1password @1password/sdk <<'JS'
const item = (i) => ({ id: i.name, title: i.name, vaultId: 'v1', fields: [{ id: 'u', fieldType: 'Text', value: 'user' }, { id: 'credential', fieldType: 'Concealed', value: i.value }] });
const own = (vault) => { if (vault !== 'v1') throw new Error(`wrong vault ${vault}`); };
module.exports = {
  ItemFieldType: { Concealed: 'Concealed' }, ItemCategory: { ApiCredentials: 'ApiCredentials' },
  async createClient({ auth }) {
    enter(auth);
    return {
      vaults: { list: async () => [{ id: 'v0', title: 'Private' }, { id: 'v1', title: 'Himmel' }] },
      items: {
        list: async (v) => { own(v); return read().map(item); },
        getAll: async (v, ids) => { own(v); return { individualResponses: read().filter((i) => ids.includes(i.name)).map((i) => ({ content: item(i) })) }; },
        get: async (v, id) => { own(v); return item(read().find((i) => i.name === id)); },
        create: async (p) => { own(p.vaultId); save([...read(), { name: p.title, value: p.fields[0].value }]); },
        put: async (p) => { own(p.vaultId); save(read().map((i) => (i.name === p.id ? { ...i, value: p.fields[1].value } : i))); },
        delete: async (v, id) => { own(v); if (fs.existsSync(`${process.env.VAULT}.readonly`)) throw new Error('read only'); save(read().filter((i) => i.name !== id)); },
      },
    };
  },
};
JS
package bitwarden @bitwarden/sdk-napi <<'JS'
const own = (org) => { if (org !== 'org-1') throw new Error(`wrong organization ${org}`); };
const home = (ids) => { if (ids.join() !== 'p1') throw new Error(`wrong project ${ids}`); };
exports.BitwardenClient = class {
  constructor(s) { if (s.apiUrl !== 'https://api.bitwarden.eu' || s.identityUrl !== 'https://identity.bitwarden.eu') throw new Error('wrong server'); }
  auth() { return { loginAccessToken: async (t) => enter(t) }; }
  projects() { return { list: async (o) => { own(o); return { data: [{ id: 'p0', name: 'Other' }, { id: 'p1', name: 'Himmel' }] }; } }; }
  secrets() {
    return {
      list: async (o) => { own(o); return { data: read().map((i) => ({ id: i.name })) }; },
      getByIds: async (ids) => ({ data: [{ key: 'TEST_HV_OTHER', value: 'other-project', projectId: 'p0' }, ...read().filter((i) => ids.includes(i.name)).map((i) => ({ id: i.name, key: i.name, value: i.value, note: '', projectId: 'p1' }))] }),
      create: async (o, key, value, note, p) => { own(o); home(p); save([...read(), { name: key, value }]); },
      update: async (o, id, key, value, note, p) => { own(o); home(p); save(read().map((i) => (i.name === id ? { ...i, value } : i))); },
      delete: async (ids) => {
        const error = fs.existsSync(`${process.env.VAULT}.readonly`) ? 'read only' : null;
        if (!error) save(read().filter((i) => !ids.includes(i.name)));
        return { data: ids.map((id) => ({ id, error })) };
      },
    };
  }
};
JS

hs() { (cd "$REPO" && env -u CLAUDECODE "$TMP/tree/scripts/lib/himmel-secrets" "$@" 2>&1); }
put() { printf '%s' "$2" | hs put --stdin "$1"; }
val() { hs get --no-dotenv "$1" | sed -n "s/^$1=//p"; }
vault() { "$REAL_NODE" "$TMP/list.js"; }
choose() { printf '{"version":1,"keys":{"store":"%s","organization":"org-1","region":"eu","vault":"Private"}}\n' "$1" >"$CONFIG"; }

for s in 1password bitwarden; do
    rm -f "$CONFIG"; kreset; : >"$NODE_LOG"
    printf '[{"name":"TEST_HV_B","value":"b-vault"},{"name":"TEST_HV_C","value":"c-vault"},{"name":"HIMMEL_UI_LOGIN","value":"login-vault"}]' >"$VAULT"
    start=$(vault)
    put TEST_HV_A a-1 >/dev/null; put TEST_HV_C c-here >/dev/null; put HIMMEL_UI_LOGIN login-here >/dev/null
    assert_eq "$s: without a choice no vault is asked" "$start|" "$(vault)|$(cat "$NODE_LOG")"
    got=$(hs connect; echo "rc=$?")
    assert_eq "$s: connect says that no vault is chosen" "rc=2" "${got##*$'\n'}"

    choose "$s"
    got=$(put TEST_HV_A a-9; echo "rc=$?")
    assert_eq "$s: without a token nothing is stored" "rc=2|a-1" "${got##*$'\n'}|$(val TEST_HV_A)"
    got=$(HIMMELCTL_OPERATOR_PROC="$TMP/agent" put HIMMEL_VAULT_TOKEN tok-good; echo "rc=$?")
    assert_eq "$s: an agent cannot save a vault's token" "rc=2|0" "${got##*$'\n'}|$(grep -c HIMMEL_VAULT_TOKEN "$KSTUB_STORE")"
    put HIMMEL_VAULT_TOKEN tok-good >/dev/null
    got=$(HIMMELCTL_OPERATOR_PROC="$TMP/agent" hs connect --yes </dev/null; echo "rc=$?")
    assert_eq "$s: an agent cannot connect a vault" "rc=2|$start|" "${got##*$'\n'}|$(vault)|$(val TEST_HV_B)"
    got=$(hs same-value HIMMEL_VAULT_TOKEN <<<tok-good; echo "rc=$?")
    assert_eq "$s: nobody can try out a vault's token" "rc=2" "${got##*$'\n'}"
    got=$(hs connect </dev/null; echo "rc=$?")
    assert_eq "$s: connect moves nothing without a yes" "rc=2|$start|" "${got##*$'\n'}|$(vault)|$(val TEST_HV_B)"
    got=$(hs connect --yes </dev/null; echo "rc=$?")
    assert_eq "$s: connect ends well" "rc=0" "$(grep '^rc=0$' <<<"$got" || printf '%s' "$got")"
    assert_eq "$s: the vault has this computer's key, its own stay, the login does not go" "HIMMEL_UI_LOGIN=login-vault|TEST_HV_A=a-1|TEST_HV_B=b-vault|TEST_HV_C=c-vault" "$(vault)"
    assert_eq "$s: the keyring has the vault's keys, not its login" "a-1|b-vault|c-vault|login-here" "$(val TEST_HV_A)|$(val TEST_HV_B)|$(val TEST_HV_C)|$(val HIMMEL_UI_LOGIN)"
    assert_eq "$s: the value that lost is kept" "1" "$(grep -c 'service=himmel-previous key=TEST_HV_C.*c-here' "$KSTUB_STORE")"

    put TEST_HV_A a-2 >/dev/null; put TEST_HV_D d-1 >/dev/null
    assert_eq "$s: put changes both" "1|1|a-2|d-1" "$(vault | grep -c 'TEST_HV_A=a-2')|$(vault | grep -c 'TEST_HV_D=d-1')|$(val TEST_HV_A)|$(val TEST_HV_D)"
    hs put --remove TEST_HV_D >/dev/null
    assert_eq "$s: remove takes it out of both" "0|" "$(vault | grep -c TEST_HV_D)|$(val TEST_HV_D)"
    printf '%s' p-1 | hs put --project --stdin TEST_HV_P >/dev/null
    assert_eq "$s: a key of one project stays here" "0|p-1" "$(vault | grep -c TEST_HV_P)|$(val TEST_HV_P)"

    : >"$VAULT.down"
    got=$(put TEST_HV_A a-3; echo "rc=$?"; hs put --remove TEST_HV_B; echo "rc=$?")
    assert_eq "$s: and what was kept before stays kept" "1" "$(grep -c 'service=himmel-previous key=TEST_HV_A.*a-1' "$KSTUB_STORE")"
    rm "$VAULT.down"
    assert_eq "$s: a vault that refuses leaves the keyring as it was" "2|a-2|b-vault" "$(grep -c '^rc=2$' <<<"$got")|$(val TEST_HV_A)|$(val TEST_HV_B)"
    assert_eq "$s: and its message names neither token nor value" "0" "$(grep -c 'tok-good\|a-3' <<<"$got")"

    : >"$VAULT.readonly"
    got=$(hs put --remove TEST_HV_B; echo "rc=$?")
    rm "$VAULT.readonly"
    assert_eq "$s: an access that may only read removes nothing here either" "rc=2|b-vault" "${got##*$'\n'}|$(val TEST_HV_B)"
    got=$(HIMMELCTL_OPERATOR_PROC="$TMP/agent" hs put --remove HIMMEL_VAULT_TOKEN; echo "rc=$?")
    assert_eq "$s: an agent cannot remove a vault's token" "rc=2|1" "${got##*$'\n'}|$(grep -c 'service=himmel key=HIMMEL_VAULT_TOKEN' "$KSTUB_STORE")"

    "$REAL_NODE" -e 'const fs=require("fs"),f=process.env.VAULT;fs.writeFileSync(f,JSON.stringify(JSON.parse(fs.readFileSync(f,"utf8")).filter((i)=>i.name!=="TEST_HV_C").map((i)=>i.name==="TEST_HV_B"?{...i,value:"b-new"}:i)))'
    got=$(hs connect </dev/null; echo "rc=$?")
    assert_eq "$s: connect takes no other value without a yes, and names the key" "rc=2|b-vault|1" "${got##*$'\n'}|$(val TEST_HV_B)|$(grep -c 'another value.* TEST_HV_B' <<<"$got")"
    cp "$VAULT" "$VAULT.keep"
    "$REAL_NODE" -e 'const fs=require("fs"),f=process.env.VAULT,a=JSON.parse(fs.readFileSync(f.concat(".keep"),"utf8"));fs.writeFileSync(f,JSON.stringify([...a.map((i)=>i.name==="TEST_HV_B"?{...i,value:"b-vault"}:i),{name:"TEST_HV_C",value:"c-vault"},{name:"TEST_HV_N",value:"n-vault"}]))'
    got=$(hs connect </dev/null; echo "rc=$?")
    mv "$VAULT.keep" "$VAULT"
    assert_eq "$s: a key that only the vault has comes here only after a yes" "rc=2||These keys of the vault are not on this computer yet and are copied here: TEST_HV_N" "${got##*$'\n'}|$(val TEST_HV_N)|$(grep '^These keys' <<<"$got")"
    got=$(HIMMELCTL_OPERATOR_PROC="$TMP/agent" hs sync; echo "rc=$?")
    assert_eq "$s: an agent cannot take the vault's keys" "rc=2|b-vault" "${got##*$'\n'}|$(val TEST_HV_B)"
    printf '{"version":1,"keys":{"store":"nowhere"}}\n' >"$TMP/other.json"
    HIMMEL_LUNA_CONFIG_PATH="$TMP/other.json" PATH="$TMP/own:$PATH" hs sync >/dev/null
    assert_eq "$s: a node, timeout or keyring command of somebody's own never gets the token" "0" "$(cat "$TMP/own/took" /dev/null 2>/dev/null | grep -c tok-good)"
    assert_eq "$s: sync takes the vault's change and deletes nothing here" "b-new|c-vault" "$(val TEST_HV_B)|$(val TEST_HV_C)"

    got=$(hs get HIMMEL_VAULT_TOKEN; hs verify HIMMEL_VAULT_TOKEN; hs exec --keys HIMMEL_VAULT_TOKEN -- sh "$TMP/show.sh")
    assert_eq "$s: the token is never handed out" "0|1" "$(grep -c tok-good <<<"$got")|$(grep -c '^\[none\]$' <<<"$got")"
    hs export-env "$TMP/$s.txt" >/dev/null
    assert_eq "$s: export-env writes the keys without the token" "1|0" "$(grep -c '^TEST_HV_A=a-2$' "$TMP/$s.txt")|$(grep -c tok-good "$TMP/$s.txt")"
    assert_eq "$s: no argument list has a token or a value" "0" "$(grep -c 'tok-good\|a-2\|d-1\|b-new' "$NODE_LOG")"
done

choose nowhere
kreset
got=$(put TEST_HV_A a-1; echo "rc=$?")
assert_eq "a store that does not exist stores nothing" "rc=2|" "${got##*$'\n'}|$(val TEST_HV_A)"

echo
if [ "$FAILED" -eq 0 ]; then echo "All himmel-secrets vault tests passed."; else echo "$FAILED himmel-secrets vault test(s) failed."; exit 1; fi

#!/usr/bin/env bash
# evidence: On macOS, a failed Keychain lookup of an existing UI login is an error, so the first-time setup stores nothing over it, and a Mac with no stored login can still set the first one.
# verify: fix
# mutate: scripts/config-ui/login.ts::if (process.platform === "darwin") return keychainHoldsItem(env);
set -u
# not-shown: the real macOS login Keychain; the run stubs uname and security and overrides process.platform

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$(pwd -P)"
[ -f scripts/config-ui/login.ts ] || fail "no login module at this ref"
bun="$(command -v bun)" || fail "no bun"
w="$(mktemp -d "${TMPDIR:?}/ev-13413.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/h/Library/Keychains" "$w/conf" || fail "fixture folders"
(cd "$w/h/Library/Keychains" && : >login.keychain-db) || fail "fixture keychain file"

for t in bash git od tr perl timeout cat cut grep sed rm mv ln mkdir dirname readlink env awk; do
    p="$(command -v "$t")" && ln -s "$p" "$w/bin/$t"
done
printf '#!/bin/sh\necho Darwin\n' >"$w/bin/uname"
cat >"$w/bin/security" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    show-keychain-info) exit 0 ;;
    find-generic-password)
        case " $* " in
            *" -w "*) [ -z "${LOOKUP_FAIL:-}" ] || exit 1
                [ -s "$KSTUB_STORE" ] || exit 44
                cat "$KSTUB_STORE"; echo ;;
            *) [ -s "$KSTUB_STORE" ] || exit 44 ;;
        esac ;;
    -i)
        IFS= read -r line
        eval "set -- $line"
        while [ "$#" -gt 1 ] && [ "$1" != -X ]; do shift; done
        printf '%s' "$2" | perl -ne 'print pack("H*", $_)' >"$KSTUB_STORE" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$w/bin/uname" "$w/bin/security"
[ "$(PATH="$w/bin" command -v security)" = "$w/bin/security" ] || fail "the stub security is not the one on the PATH"

cat >"$w/run.mjs" <<'EOF' || fail "cannot write the run script"
import { readFileSync, writeFileSync } from "node:fs";
Object.defineProperty(process, "platform", { value: "darwin" });
const [repo, w] = process.argv.slice(2);
const { writeLogin, readLogin } = await import(`${repo}/scripts/config-ui/login.ts`);
// TMPDIR tells the secret writer that the stand-in Keychain tool lies in a scratch folder.
const env = { PATH: `${w}/bin`, HOME: `${w}/h`, TMPDIR: process.env.TMPDIR, HIMMEL_CONFIG_DIR: `${w}/conf`, KSTUB_STORE: `${w}/item` };
const file = `${w}/ui-login`;
let bad = 0;
const check = (what, ok) => { console.log(`   ${ok ? "ok  " : "FAIL"} ${what}`); if (!ok) bad = 1; };

const old = JSON.stringify({ user: "old", salt: "ab".repeat(16), hash: "cd".repeat(64) });
writeFileSync(env.KSTUB_STORE, old);
console.log("1. a login is stored and the value lookup fails");
let err = "";
try { writeLogin(file, "intruder", "password-1234", { createOnly: true, env: Object.assign({}, env, { LOOKUP_FAIL: "1" }) }); } catch (e) { err = e.message; }
check("first-time setup is refused because the lookup failed", /lookup failed although it holds a login/.test(err));
check("the stored login is unchanged", readFileSync(env.KSTUB_STORE, "utf8") === old);

writeFileSync(env.KSTUB_STORE, "");
console.log("2. no login is stored");
check("reading says no login", readLogin(file, env) === null);
try { writeLogin(file, "first", "password-1234", { createOnly: true, env }); } catch (e) { console.log(`   ${e.message}`); }
check("first-time setup stores the login in the Keychain", readFileSync(env.KSTUB_STORE, "utf8").includes('"first"') && readLogin(file, env)?.user === "first");
process.exit(bad);
EOF

env -u NODE_ENV "$bun" "$w/run.mjs" "$repo" "$w"
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "a Mac reads a failed Keychain lookup as no login, or cannot set the first one"
echo "EVIDENCE-CLAIM holds"

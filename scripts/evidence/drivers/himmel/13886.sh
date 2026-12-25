#!/usr/bin/env bash
# verify: feature
# tools: bun
# evidence: The sign-in of the web app, run by Bun (https://bun.com/docs/runtime) with a made-up clock and password, lasts while it is used, ends after 12 hours without use and 7 days after it began, is still known to a new server over the same file, and ends for good with a sign-out or a new password; the file holds no value that signs somebody in
# mutate: scripts/config-ui/login.ts::s.used = t;
# not-shown: the page in a browser (the Playwright suite, https://playwright.dev, drives that), the operating system's key store, and a server process that really restarts (the sign-in suite starts one)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
export HIMMEL_SECRETS_KEYRING=off

js="$(cat <<'JS'
import { randomBytes, scryptSync } from "node:crypto";
import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
const { createAuth, SESSION_COOKIE } = await import(process.env.LOGIN);
const w = process.env.W, login = `${w}/login`, file = `${w}/sessions`, HOUR = 3_600_000;
const env = { ...process.env, HOME: w };
const set = (pw) => { const salt = randomBytes(16).toString("hex"); writeFileSync(login, JSON.stringify({ user: "me", salt, hash: scryptSync(pw, salt, 64).toString("hex") }), { mode: 0o600 }); };
let t = 1_768_000_000_000;
const server = () => createAuth(login, () => t, env, file);
const pw = () => randomBytes(12).toString("hex");
let word = pw(), auth;
set(word);
auth = server();
const signIn = () => `${SESSION_COOKIE}=${auth.login("me", word).session}`;
const knows = (c) => (auth.session(c) ? "signed in" : "signed out");
let c = signIn();
for (let i = 0; i < 3; i++) { t += 11 * HOUR; knows(c); }
console.log(`used every 11 hours, 33 hours on: ${knows(c)}`);
const raw = existsSync(file) ? readFileSync(file, "utf8") : "";
console.log(`the file: ${raw ? `mode ${(statSync(file).mode & 0o777).toString(8)}, cookie in it: ${raw.includes(c.split("=")[1])}` : "none"}`);
auth = server();
console.log(`after a restart: ${knows(c)}`);
t += 12 * HOUR;
console.log(`12 hours without use: ${knows(c)}`);
c = signIn();
for (let i = 0; i < 16; i++) { t += 10 * HOUR; knows(c); }
const before = knows(c);
t += 8 * HOUR;
console.log(`used all the time, 160 hours on: ${before}, 168 hours on: ${knows(c)}`);
c = signIn(); auth.logout(c); auth = server();
console.log(`signed out, after a restart: ${knows(c)}`);
c = signIn(); word = pw(); set(word); auth = server();
console.log(`new password, after a restart: ${knows(c)}`);
JS
)"
got="$(W="$w" LOGIN="$PWD/scripts/config-ui/login.ts" bun -e "$js" 2>"$w/err")" || { cat "$w/err"; fail "the sign-in could not be run"; }
echo "$got"
[ "$got" = "used every 11 hours, 33 hours on: signed in
the file: mode 600, cookie in it: false
after a restart: signed in
12 hours without use: signed out
used all the time, 160 hours on: signed in, 168 hours on: signed out
signed out, after a restart: signed out
new password, after a restart: signed out" ] || fail "a sign-in does not last as long as it should, or longer"
echo "EVIDENCE-CLAIM holds"

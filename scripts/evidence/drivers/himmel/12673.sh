#!/usr/bin/env bash
# evidence: A fresh bridge root with no outgoing folder builds the sandbox envelope, creating outgoing mode 0700, while a symlinked outgoing is still refused and left alone.
# mutate: scripts/telegram/run.ts::try { mkdirSync(path, { mode: 0o700 }); } catch (e) { if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e; }
# tools: bun
# not-shown: a live Telegram message and a real sandboxed claude session; the fixture drives bridgeEnvelope through its seams (https://core.telegram.org/bots/api).
set -uo pipefail
umask 077
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
root=$PWD
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
probe="$root/.ev-12673-probe.ts"
trap 'rm -rf "$w" "$probe"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$w/hm/.claude" "$w/himmel" "$w/bridge/sessions/__chat__" "$w/handovers" "$w/managed" "$w/vault/.claude" "$w/primary/scripts/handover" "$w/keys" || exit 2
: > "$w/vault/CLAUDE.md"
echo '{}' > "$w/himmel/config.json"
git init -q "$w/vault" && git init -q "$w/primary" || exit 2
cat > "$probe" <<'TS'
import { bridgeEnvelope } from "./scripts/telegram/run";
import { lstatSync, mkdirSync, readlinkSync, rmSync, symlinkSync } from "node:fs";
process.umask(0o000);
const w = process.env.EV_W!;
const p = (s: string) => `${w}/${s}`;
const run = () => bridgeEnvelope({ spawn: { session: "__chat__", chat: 12345, routed: false, releaseWrite: true }, cwd: p("vault"), seams: {
  home: p("hm"), configDir: p("hm/.claude"), managedSettings: p("managed/m.json"), bridgeRoot: p("bridge"), handoverRoot: p("handovers"),
  himmelDir: p("himmel"), primary: p("primary"), releaseRoot: p("handovers/r"), hostNs: p("host/host-ns"), jiraHost: "jira.invalid", releaseKeyDir: p("keys") } } as any);
try { run(); } catch (e) { console.log("FRESH-ERR " + String((e as Error).message).slice(0, 160)); process.exit(0); }
const st = lstatSync(p("bridge/outgoing"));
console.log(`FRESH-OK ${st.isDirectory() ? "dir" : "other"} ${(st.mode & 0o777).toString(8)}`);
rmSync(p("bridge/outgoing"), { recursive: true });
mkdirSync(p("elsewhere"));
symlinkSync(p("elsewhere"), p("bridge/outgoing"));
try { run(); console.log("LINK-FOLLOWED"); } catch (e) { console.log(/outgoing folder.*symlink/.test(String((e as Error).message)) ? "LINK-REFUSED" : "LINK-OTHER-ERR"); }
console.log("LINK-INTACT " + (lstatSync(p("bridge/outgoing")).isSymbolicLink() && readlinkSync(p("bridge/outgoing")) === p("elsewhere")));
TS
out="$(EV_W="$w" bun "$probe" 2>&1)" || fail "probe crashed: $(head -c 300 <<<"$out")"
echo "$out"
grep -q '^FRESH-OK dir 700$' <<<"$out" || fail "a fresh bridge root did not get outgoing 0700"
grep -q '^LINK-REFUSED$' <<<"$out" || fail "a symlinked outgoing was not refused"
grep -q '^LINK-INTACT true$' <<<"$out" || fail "the outgoing symlink was replaced"
echo "EVIDENCE-CLAIM holds"

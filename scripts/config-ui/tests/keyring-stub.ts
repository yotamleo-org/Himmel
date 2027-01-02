// A stub keyring for the himmel-secrets resolver: secret-tool, busctl and, on macOS, security first on PATH, items in a TSV file.
// Every login test that touches the vault passes this env, so none reaches the real keyring.
import { execFileSync } from "node:child_process";
import { chmodSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve, sep } from "node:path";

const SECRET_TOOL = [
  "#!/usr/bin/env bash",
  'verb="$1"; shift',
  '[ "${1:-}" = --all ] && shift',
  '[ "$verb" = store ] && shift 2',
  'q=""',
  'while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done',
  'q="${q# }"',
  'case "$verb" in',
  "  store)",
  "    IFS= read -r val || true",
  '    if [ -e "$KSTUB_STORE.hold" ]; then : >"$KSTUB_STORE.held"; while [ -e "$KSTUB_STORE.hold" ]; do sleep 0.05; done; fi',
  '    [ -n "${KSTUB_STORE_NOOP:-}" ] && exit 0',
  '    { grep -vF "$q"$\'\\t\' "$KSTUB_STORE" || true; } >"$KSTUB_STORE.n"',
  '    printf \'%s\\t%s\\n\' "$q" "$val" >>"$KSTUB_STORE.n"',
  '    mv "$KSTUB_STORE.n" "$KSTUB_STORE"; exit 0 ;;',
  "  clear)",
  '    grep -qF "$q"$\'\\t\' "$KSTUB_STORE" || exit 1',
  '    { grep -vF "$q"$\'\\t\' "$KSTUB_STORE" || true; } >"$KSTUB_STORE.n"',
  '    mv "$KSTUB_STORE.n" "$KSTUB_STORE"; exit 0 ;;',
  "  lookup)",
  '    [ -n "${KSTUB_LOOKUP_FAIL:-}" ] && exit 1',
  '    while IFS="$(printf \'\\t\')" read -r attrs val; do',
  "      m=1",
  '      for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done',
  '      if [ "$m" = 1 ]; then printf \'%s\' "$val" | tr "\\036" "\\n"; exit 0; fi',
  '    done <"$KSTUB_STORE"; exit 1 ;;',
  "  search)",
  '    [ -n "${KSTUB_SEARCH_FAIL:-}" ] && { echo "secret-tool: Cannot autolaunch D-Bus" >&2; exit 1; }',
  '    [ -n "${KSTUB_SEARCH_KILL:-}" ] && kill -TERM $$',
  '    while IFS="$(printf \'\\t\')" read -r attrs val; do',
  "      m=1",
  '      for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done',
  '      if [ "$m" = 1 ]; then found=1; for a in $attrs; do printf \'attribute.%s = %s\\n\' "${a%%=*}" "${a#*=}" >&2; done; fi',
  '    done <"$KSTUB_STORE"',
  '    [ -n "${KSTUB_SEARCH_RC1:-}" ] && [ "${found:-0}" = 0 ] && exit 1',
  "    exit 0 ;;",
  "esac",
  "exit 1",
].join("\n") + "\n";

const BUSCTL = [
  "#!/usr/bin/env bash",
  'case "$*" in *" Locked") if [ -e "$KSTUB_STORE.locked" ]; then echo "b true"; else echo "b ${KSTUB_LOCKED:-false}"; fi ;; esac',
].join("\n") + "\n";

const SECURITY = [
  "#!/usr/bin/env bash",
  'attrs() { case "$1" in *:project:*) q="service=${1%%:*} key=$2 project=${1#*:project:}" ;; *) q="service=$1 key=$2 scope=user" ;; esac; }',
  'locked() { [ -e "$KSTUB_STORE.locked" ] || [ "${KSTUB_LOCKED:-false}" = true ]; }',
  'verb="${1:-}"; [ $# -gt 0 ] && shift',
  'case "$verb" in',
  "  show-keychain-info)",
  "    locked && exit 36",
  "    exit 0 ;;",
  "  find-generic-password)",
  "    locked && exit 36",
  '    svc="" acct="" w=0',
  '    while [ $# -gt 0 ]; do case "$1" in -s) svc="$2"; shift 2 ;; -a) acct="$2"; shift 2 ;; -w) w=1; shift ;; *) shift ;; esac; done',
  '    if [ "$w" = 1 ]; then',
  '      [ -n "${KSTUB_LOOKUP_FAIL:-}" ] && exit 1',
  "    else",
  '      [ -n "${KSTUB_SEARCH_FAIL:-}" ] && exit 1',
  '      [ -n "${KSTUB_SEARCH_HANG:-}" ] && exec sleep 30',
  '      [ -n "${KSTUB_SEARCH_KILL:-}" ] && kill -TERM $$',
  "    fi",
  '    attrs "$svc" "$acct"',
  '    while IFS=$\'\\t\' read -r a val; do',
  '      if [ "$a" = "$q" ]; then [ "$w" = 0 ] || printf \'%s\\n\' "$val"; exit 0; fi',
  '    done <"$KSTUB_STORE"; exit 44 ;;',
  "  delete-generic-password)",
  "    locked && exit 36",
  '    attrs "$2" "$4"',
  '    grep -qF "$q"$\'\\t\' "$KSTUB_STORE" || exit 44',
  '    { grep -vF "$q"$\'\\t\' "$KSTUB_STORE" || true; } >"$KSTUB_STORE.n"',
  '    mv "$KSTUB_STORE.n" "$KSTUB_STORE"; exit 0 ;;',
  "  dump-keychain)",
  '    [ -n "${KSTUB_SEARCH_FAIL:-}" ] && exit 1',
  '    while IFS=$\'\\t\' read -r a val; do',
  '      k="${a#* key=}"; k="${k%% *}"; svc="${a#service=}"; svc="${svc%% *}"',
  '      case "$a" in *" scope=user") ;; *) svc="$svc:project:${a#* project=}" ;; esac',
  '      printf \'class: "genp"\\nattributes:\\n    "acct"<blob>="%s"\\n    "svce"<blob>="%s"\\n\' "$k" "$svc"',
  '    done <"$KSTUB_STORE"; exit 0 ;;',
  "  -i)",
  "    while IFS= read -r line; do",
  '      locked && { echo "security: User interaction is not allowed." >&2; continue; }',
  '      eval "set -- $line"',
  '      [ "$1" = add-generic-password ] || { echo "security: unknown command $1" >&2; continue; }',
  '      shift; svc="" acct="" hex=""',
  '      if [ -e "$KSTUB_STORE.hold" ]; then : >"$KSTUB_STORE.held"; while [ -e "$KSTUB_STORE.hold" ]; do sleep 0.05; done; fi',
  '      while [ $# -gt 0 ]; do case "$1" in -s) svc="$2"; shift 2 ;; -a) acct="$2"; shift 2 ;; -X) hex="$2"; shift 2 ;; -l) shift 2 ;; *) shift ;; esac; done',
  '      [ -n "${KSTUB_STORE_NOOP:-}" ] && continue',
  '      attrs "$svc" "$acct"',
  '      val=$(printf \'%s\' "$hex" | perl -ne \'print pack("H*", $_)\')',
  '      { grep -vF "$q"$\'\\t\' "$KSTUB_STORE" || true; } >"$KSTUB_STORE.n"',
  '      printf \'%s\\t%s\\n\' "$q" "$val" >>"$KSTUB_STORE.n"',
  '      mv "$KSTUB_STORE.n" "$KSTUB_STORE"',
  "    done",
  "    exit 0 ;;",
  "esac",
  "exit 1",
].join("\n") + "\n";

function canonicalPath(p: string): string {
  let cur = resolve(p);
  const tail: string[] = [];
  for (;;) {
    try {
      return join(realpathSync(cur), ...tail);
    } catch (e: unknown) {
      if ((e as NodeJS.ErrnoException)?.code !== "ENOENT" || lstatSync(cur, { throwIfNoEntry: false })) throw e;
      const parent = dirname(cur);
      if (parent === cur) return join(cur, ...tail);
      tail.unshift(basename(cur));
      cur = parent;
    }
  }
}

export function stubKeychain(home: string): void {
  if (process.platform !== "darwin") return;
  const tmpPrefix = realpathSync(tmpdir()) + sep;
  const lib = join(home, "Library"), dir = join(lib, "Keychains"), file = join(dir, "login.keychain-db");
  if ([home, lib, dir, file].some((p) => !canonicalPath(p).startsWith(tmpPrefix))) {
    throw new Error(`the stub keychain goes in a made-up home only, not ${home}`);
  }
  mkdirSync(dir, { recursive: true });
  writeFileSync(file, "", { flag: "a" });
  if (statSync(file).size !== 0) throw new Error(`${file} is not the stub's empty keychain`);
}

let goneDir = "";
function afterTeardownBin(): string {
  if (!goneDir) {
    goneDir = mkdtempSync(join(tmpdir(), "kstub-gone-"));
    writeFileSync(join(goneDir, "security"), "#!/bin/sh\nexit 44\n", { mode: 0o755 });
  }
  return goneDir;
}

export const KEYRING_TOOL = process.platform === "darwin" ? "security" : "secret-tool";

export function stubHostKeyring(dir: string) {
  const k = stubKeyring(dir);
  if (process.platform === "darwin") rmSync(join(dir, "kbin", "secret-tool"));
  return k;
}

export function stubKeyring(dir: string) {
  const bin = join(dir, "kbin"), store = join(dir, "keyring.tsv"), mac = process.platform === "darwin";
  mkdirSync(bin, { recursive: true });
  writeFileSync(store, "");
  for (const [name, body] of [["secret-tool", SECRET_TOOL], ["busctl", BUSCTL], ...(mac ? [["security", SECURITY]] : [])]) {
    writeFileSync(join(bin, name), body);
    chmodSync(join(bin, name), 0o755);
  }
  const env: Record<string, string> = {
    PATH: [bin, ...(mac ? [afterTeardownBin()] : []), process.env.PATH].join(":"),
    KSTUB_STORE: store,
    DBUS_SESSION_BUS_ADDRESS: `unix:path=${join(dir, "stub-bus")}`,
    ...(process.env.TMPDIR ? { TMPDIR: process.env.TMPDIR } : {}),
  };
  if (mac) {
    env.HOME = join(dir, "home");
    stubKeychain(env.HOME);
    if (execFileSync("/bin/sh", ["-c", "command -v security"], { env: { PATH: env.PATH }, encoding: "utf8" }).trim() !== join(bin, "security")) throw new Error("security does not resolve to the stand-in");
  }
  const get = (key: string): string | null => {
    for (const line of readFileSync(store, "utf8").split("\n")) {
      const [attrs, val] = line.split("\t");
      if (attrs === `service=himmel key=${key} scope=user`) return val;
    }
    return null;
  };
  const put = (key: string, value: string) => writeFileSync(store, `${readFileSync(store, "utf8")}service=himmel key=${key} scope=user\t${value.replace(/\n/g, "\x1e")}\n`);
  const putProject = (key: string, value: string, project: string) => writeFileSync(store, `${readFileSync(store, "utf8")}service=himmel key=${key} project=${project}\t${value}\n`);
  const lock = () => writeFileSync(`${store}.locked`, "");
  const unlock = () => rmSync(`${store}.locked`, { force: true });
  return { env, store, get, put, putProject, lock, unlock, raw: () => readFileSync(store, "utf8") };
}

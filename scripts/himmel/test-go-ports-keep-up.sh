#!/usr/bin/env bash
# Promise: a ported check that the live list or the pin file switches on never falls behind the code of its bash file, of a file that one reads, or the pinned shfmt, and a changed comment is no difference; for the other ports the difference is reported.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)" || exit 1
compare() {
node - "$root" <<'EOF'
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const root = process.argv[2];
const { sourcedClosure } = require(path.join(root, 'scripts/hooks/hook-integrity.js'));
const own = process.env.GO_PORTS_LIST;
const LIST = own || 'core/internal/guards/ported.sha256';
const CODE = process.env.GO_PORTS_CODE || 'core/internal/guards/ported.code';
const STALE = 'this check is ported into the Go program; change the port and compare again, then renew this sum';
const PIN = 'the pinned shfmt and the parser of the Go program differ; set both to one release and compare the ported checks again';
const read = (rel) => fs.readFileSync(path.resolve(root, rel));
const sum = (kind, ...parts) => parts.reduce((h, p) => h.update(p), crypto.createHash(kind)).digest('hex');

const { execFileSync } = require('node:child_process');
const dir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'go-ports-'));
const go = (...args) => execFileSync('go', args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env, XDG_CONFIG_HOME: dir } });
const program = path.join(dir, 'himmel');
let noProgram = '';
try {
  go('-C', path.join(root, 'core'), 'build', '-p', '4', '-o', program, './cmd/himmel');
} catch (error) {
  noProgram = error.code === 'ENOENT' && error.syscall === 'spawnSync go' ? 'no go' : String(error.stderr || error.message).trim();
}
const codeOf = (body) => {
  if (noProgram) return '';
  try {
    return execFileSync(program, ['debug', 'shell', '--code-sum'], { input: body, encoding: 'utf8', stdio: ['pipe', 'pipe', 'ignore'] }).trim();
  } catch {
    return '';
  }
};
const code = new Map(read(CODE).toString().split('\n').filter(Boolean).map((line) => line.split(' ').reverse()));
const red = new Map();
const ports = new Map();
const onlyBash = new Map();
let files = 0, port = '', shfmt = '';
for (const line of read(LIST).toString().split('\n')) {
  if (!line || line.startsWith('#')) continue;
  const check = /^check (\S+\.sh)$/.exec(line);
  const row = /^([0-9a-f]{64}) ([0-9a-f]{40}) (\S+)$/.exec(line);
  const bash = /^bash (\S+\.sh)$/.exec(line);
  const pin = /^shfmt (\d+\.\d+\.\d+)$/.exec(line);
  if (check && !ports.has(check[1])) ports.set(port = check[1], new Map());
  else if (row && port && !ports.get(port).has(row[3]) && !onlyBash.get(port)?.has(row[3])) { ports.get(port).set(row[3], row); files += 1; }
  else if (bash && port && !ports.get(port).has(bash[1]) && !onlyBash.get(port)?.has(bash[1])) onlyBash.set(port, (onlyBash.get(port) || new Set()).add(bash[1]));
  else if (pin && !shfmt) shfmt = pin[1];
  else red.set(`${LIST}: ${line}`, 'no check, no sums with their path and no shfmt version, or there twice');
}
if (!ports.size) red.set(LIST, 'lists no check');

// The names the live list and the pin file switch on, with the members of a
// list they name. A chain the pin file holds is asked of the program too.
const live = new Set();
// The value is one quoted string with one entry per line.
const pinned = [...read('scripts/hooks/lib/phase-pin.sh').toString().matchAll(/^export PHASE_PIN_ENTRY='([^']*)'/gm)].map((m) => m[1]).join('\n');
const asked = `${read('scripts/himmel/phase/live')}\n${read('scripts/himmel/phase/plugin')}\n${read('scripts/himmel/phase/antigravity')}\n${pinned.split('\n').map((l) => `pin ${l}`).join('\n')}`;
for (const line of asked.split('\n')) {
  const [event, name] = line.trim().split(/\s+/);
  if (!name || event.startsWith('#')) continue;
  live.add(`${name}.sh`);
  for (const list of [`${name}.checks`, `${event}.${name}.checks`]) {
    const at = path.join(root, 'scripts/himmel/phase', list);
    if (fs.existsSync(at)) for (const member of fs.readFileSync(at, 'utf8').split('\n')) live.add(member);
  }
}
const noted = new Map();
const anyLive = [...ports.keys()].some((name) => live.has(name));

for (const [name, sums] of ports) {
  const say = (what) => (live.has(name) ? red : noted).set(`${name}: ${what}`, STALE);
  if (!sums.has(`scripts/hooks/${name}`)) say(`scripts/hooks/${name}`);
  const unread = new Set(onlyBash.get(name));
  for (const [rel, [, sha256, blob]] of sums) {
    let body;
    try { body = read(rel); } catch { say(rel); continue; }
    const fits = [sum('sha256', body) === sha256, sum('sha1', `blob ${body.length}\0`, body) === blob];
    const same = fits[0] && fits[1];
    const now = rel.endsWith('.sh') ? codeOf(body) : '';
    if (fits[0] !== fits[1] || (!same && !(now && now === code.get(blob)))) say(rel);
    if (same && now && now !== code.get(blob)) red.set(`${CODE}: ${rel}`, `add this line, sorted by its second word: ${now} ${blob}`);
    if (!rel.endsWith('.sh')) continue;
    const { libs, unresolved } = sourcedClosure(path.join(root, rel), root);
    if (unresolved.length) say(`${rel} reads in ${unresolved.join(' | ')}`);
    for (const lib of libs) {
      const at = path.relative(root, lib);
      if (!sums.has(at) && !onlyBash.get(name)?.has(at)) say(at);
      unread.delete(at);
    }
  }
  for (const rel of unread) red.set(`${name}: bash ${rel}`, 'no file of this check reads it in; take the line out');
}

for (const [rel, pattern] of [
  ['.github/ci-image/Dockerfile', /^ARG SHFMT_VERSION=(\S+)$/m],
  ['.github/workflows/ci.yml', /SHFMT_VER=([0-9.]+)/],
  ['core/go.mod', /^\s*mvdan\.cc\/sh\/v3 v(\S+)$/m],
]) {
  const found = pattern.exec(read(rel).toString());
  if (!shfmt || !found || found[1] !== shfmt) (anyLive ? red : noted).set(rel, PIN);
}

// The list names the pinned release; the program that is built has to hold it,
// whatever go.mod replaces.
if (noProgram === 'no go') console.log('SKIP the parser inside the built program and the code without comments: no go on PATH');
else if (noProgram) red.set('the built program', noProgram);
else if (!own) try {
  const named = /^\s*mvdan\.cc\/sh\/v3 v(\S+)$/m.exec(read('core/go.mod').toString())?.[1];
  const dep = /^\tdep\tmvdan\.cc\/sh\/v3\tv([^\s]+).*(?:\n\t=>\t\S+\tv([^\s]+))?/m.exec(go('version', '-m', program));
  const built = dep?.[2] ?? dep?.[1];
  if (!named || built !== named) (anyLive ? red : noted).set('the built program', `holds parser ${built}, core/go.mod names ${named}`);
  else console.log(`ok   the built program holds parser ${built}, the one core/go.mod names`);
} catch (error) {
  red.set('the built program', String(error.stderr || error.message).trim());
}
fs.rmSync(dir, { recursive: true, force: true });

for (const [name, why] of noted) console.log(`NOTE ${name}: ${why} (no live port, so not red)`);
for (const [name, why] of red) console.log(`FAIL ${name}: ${why}`);
if (!red.size && !noted.size) console.log(`ok   ${files} files of ${ports.size} checks and shfmt ${shfmt} are those the Go program was compared with`);
process.exit(red.size ? 1 : 0);
EOF
}

compare
rc=$?

own="$(mktemp -t go-ports-list.XXXXXX)" || exit 1
trap 'rm -f "$own" "$own.code" "$own.code.was"' EXIT
sed 's|^[0-9a-f]\{64\}\( [0-9a-f]\{40\} scripts/hooks/block-read-secrets\.sh\)$|0000000000000000000000000000000000000000000000000000000000000000\1|' \
    "$root/core/internal/guards/ported.sha256" > "$own" || exit 1
out="$(GO_PORTS_LIST="$own" compare)"
if [ $? = 1 ] && grep -q '^FAIL block-read-secrets\.sh: scripts/hooks/block-read-secrets\.sh' <<<"$out"; then
    echo "ok   a chain's port that is behind turns this red"
else
    echo "FAIL a chain's port that is behind did not turn this red"
    rc=1
fi
if command -v go > /dev/null 2>&1; then
    row=$(grep -m 1 ' scripts/hooks/block-read-secrets\.sh$' "$root/core/internal/guards/ported.sha256")
    read -r _ blob _ <<< "$row"
    other_sha=$(printf '1%.0s' {1..64}) other_blob=$(printf '1%.0s' {1..40})
    sed "s|^[0-9a-f]\{64\} $blob |$other_sha $other_blob |" "$root/core/internal/guards/ported.sha256" > "$own" || exit 1
    sed -n "s| $blob\$| $other_blob|p" "$root/core/internal/guards/ported.code" > "$own.code" || exit 1
    cat "$root/core/internal/guards/ported.code" >> "$own.code"
    for kind in comment command; do
        [ "$kind" = comment ] || sed -i.was "s|^[0-9a-f]\{64\} $other_blob\$|$other_sha $other_blob|" "$own.code"
        out="$(GO_PORTS_LIST="$own" GO_PORTS_CODE="$own.code" compare)"
        got="$? $(grep -c '^FAIL block-read-secrets\.sh: scripts/hooks/block-read-secrets\.sh' <<<"$out")"
        want='0 0'
        [ "$kind" = comment ] || want='1 1'
        if [ "$got" = "$want" ]; then
            echo "ok   another $kind in a live check's file: $want"
        else
            echo "FAIL another $kind in a live check's file: $got, want $want"
            rc=1
        fi
    done
fi
sed 's|^bash scripts/lib/go-gate\.sh$|bash scripts/lib/no-such-lib.sh|' "$root/core/internal/guards/ported.sha256" > "$own" || exit 1
out="$(GO_PORTS_LIST="$own" compare)"
if [ $? = 1 ] && grep -qF 'FAIL block-whole-disk-search.sh: scripts/lib/go-gate.sh:' <<<"$out" && grep -qF 'FAIL block-whole-disk-search.sh: bash scripts/lib/no-such-lib.sh:' <<<"$out"; then
    echo "ok   a file read in that the list leaves out, and a bash line for a file nothing reads in, turn this red"
else
    echo "FAIL a file the list leaves out, or a bash line for a file nothing reads in, did not turn this red"
    rc=1
fi
for again in 'bash scripts/lib/go-gate.sh' "$(grep -m 1 ' scripts/hooks/lib/guard-unwrap\.sh$' "$root/core/internal/guards/ported.sha256")"; do
    awk -v again="$again" '{ print } $1 == "check" { on = ($2 == "block-whole-disk-search.sh") } on && $1 == "check" { print "bash " substr(again, match(again, /[^ ]*$/)) }' \
        "$root/core/internal/guards/ported.sha256" > "$own" || exit 1
    out="$(GO_PORTS_LIST="$own" compare)"
    if [ $? = 1 ] && grep -qF "FAIL $own: $again: no check," <<<"$out"; then
        echo "ok   a file named twice turns this red: ${again##* }"
    else
        echo "FAIL a file named twice did not turn this red: ${again##* }"
        rc=1
    fi
done
files="$(awk '$1 == "check" { on = ($2 == "block-whole-disk-search.sh"); next } on && NF == 3 { printf "%s ", $3 }' "$root/core/internal/guards/ported.sha256")"
if [ "$files" = "scripts/hooks/block-whole-disk-search.sh scripts/hooks/lib/hook-jq.sh scripts/hooks/lib/guard-unwrap.sh scripts/hooks/lib/shell-tokenize.sh " ]; then
    echo "ok   the whole-disk check is compared with 4 files"
else
    echo "FAIL the whole-disk check is compared with: $files"
    rc=1
fi
exit "$rc"

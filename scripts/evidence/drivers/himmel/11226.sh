#!/usr/bin/env bash
# evidence: the lane bank status reads the Antigravity Gemini pool and the Claude and GPT pool separately: an empty Claude pool refuses claude-opus-5-5 and claude-sonnet-5-5 while Gemini models stay funded, an empty Gemini pool does the reverse, and full pools admit
# verify: feature
# mutate: scripts/lanes/resolve.mjs::GEMINI_QUOTA_GROUP: group
# not-shown: a live agy /usage reply, the pool probe here is a stub (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tree="$PWD"
[ -f "$tree/scripts/lanes/resolve.mjs" ] || fail "run this driver from the repository root"
w="$(mktemp -d "${TMPDIR:?}/ev-11226.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1

cat > "$w/check.mjs" <<'JS'
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
const root = process.argv[2];
const { runBankStatus } = await import(join(root, 'scripts/lanes/resolve.mjs'));
const reg = JSON.parse(readFileSync(join(root, 'scripts/lanes/lanes.json'), 'utf8'));
const G = 'Gemini Models';
const C = 'Claude and GPT models';
const stub = (pools) => (cmd, args, opts = {}) => {
  if (cmd === 'bun') return 'opus funded measured weekly used=10% free=90%\n';
  const group = opts.env?.GEMINI_QUOTA_GROUP;
  const prefix = group === C ? 'THIRD-PARTY' : 'GEMINI';
  return prefix + '-' + pools[group] + '\n';
};
const ids = ['gemini-4-neon', 'claude-opus-5-5', 'claude-sonnet-5-5'];
const read = (pools) => {
  const s = runBankStatus('/x', {}, reg, stub(pools), { probeGemini: true });
  return ids.map((id) => id + ' ' + s.get(id)?.guardState).join(', ');
};
console.log('claude pool empty: ' + read({ [G]: 'ADMIT', [C]: 'EMPTY' }));
console.log('gemini pool empty: ' + read({ [G]: 'EMPTY', [C]: 'ADMIT' }));
console.log('both full:         ' + read({ [G]: 'ADMIT', [C]: 'ADMIT' }));
JS

echo "1. bank status per pool"
out="$(node "$w/check.mjs" "$tree" 2>&1)" || { echo "$out"; fail "the bank status probe did not run"; }
echo "$out"
echo "$out" | grep -qx 'claude pool empty: gemini-4-neon funded, claude-opus-5-5 spent, claude-sonnet-5-5 spent' || fail "an empty Claude pool did not refuse only the Claude models"
echo "$out" | grep -qx 'gemini pool empty: gemini-4-neon spent, claude-opus-5-5 funded, claude-sonnet-5-5 funded' || fail "an empty Gemini pool did not refuse only the Gemini models"
echo "$out" | grep -qx 'both full:         gemini-4-neon funded, claude-opus-5-5 funded, claude-sonnet-5-5 funded' || fail "full pools did not admit"
echo "EVIDENCE-CLAIM holds"

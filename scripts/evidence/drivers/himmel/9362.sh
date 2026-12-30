#!/usr/bin/env bash
# evidence: a pending graph batch that misses every chunk at replay is moved aside into a retired directory with no paid call, and a merged batch writes replay_body_matches to semantic-runs.jsonl.
# verify: fix
# mutate: scripts/graphify/semantic-update.sh::  if [ "$RESUME" -eq 1 ] && [ "$REPLAY_FULL" -eq 0 ] && [ "$REPLAY_BODY" -eq 0 ] && [ "$REPLAY_MISS" -gt 0 ]; then REPLAY_TOTAL_MISS=1; fi
# not-shown: live Anthropic batch API calls; semantic-batch.mjs and graphify are stand-ins here (https://github.com/yotamleo-org/Himmel)
# shellcheck disable=SC2016
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD/scripts"
work="$(mktemp -d "${TMPDIR:?}/ev-9362.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
repo="$work/repo"
mkdir -p "$repo/scripts/graphify" "$repo/scripts/lib" "$work/bin" "$work/tmp" || fail "no fixture folders"
for f in semantic-update.sh semantic-merge.py harden-graph.py harden-allowlist.json semantic-batch-shim.mjs; do
  cp "$src/graphify/$f" "$repo/scripts/graphify/$f" || fail "cannot copy $f"
done
chmod +x "$repo/scripts/graphify/semantic-batch-shim.mjs"
ln -s "$src/guardrails" "$repo/scripts/guardrails" || fail "no guardrails link"
cp "$src/lib/prim.sh" "$src/lib/llm-backend.sh" "$repo/scripts/lib/" || fail "no lib copy"
printf '#!/usr/bin/env bash\nexit 0\n' > "$repo/scripts/graphify/seed-claude-config.sh"
chmod +x "$repo/scripts/graphify/seed-claude-config.sh"

cat > "$repo/scripts/graphify/semantic-batch.mjs" <<'JS'
import { appendFileSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const [cmd, ...rest] = process.argv.slice(2);
const o = {};
for (let i = 0; i < rest.length; i += 2) o[rest[i].replace(/^--/, '')] = rest[i + 1];
const ws = process.env.EV_WS;
if (cmd === 'bound') { console.log('0.05'); process.exit(0); }
if (cmd === 'submit') {
  const ids = readdirSync(o.prompts).filter((f) => f.endsWith('.txt')).map((f) => f.slice(0, -4)).sort();
  const bodies = {};
  for (const id of ids) {
    try { bodies[readFileSync(join(o.prompts, `${id}.key`), 'utf8').trim()] = id; } catch {}
  }
  mkdirSync(o.dir, { recursive: true });
  writeFileSync(join(o.dir, 'batch.json'), JSON.stringify({ batch_id: 'msgbatch_ev', account: o.account, request_count: ids.length, custom_ids: ids, bodies, status: 'in_progress' }));
  appendFileSync(join(ws, 'batch.log'), `submit ${o.account}\n`);
  process.exit(0);
}
const sp = join(o.dir, 'batch.json');
const st = JSON.parse(readFileSync(sp, 'utf8'));
if (cmd === 'poll') {
  st.status = 'ended';
  writeFileSync(sp, JSON.stringify(st));
  process.exit(0);
}
if (cmd === 'results') {
  mkdirSync(o.out, { recursive: true });
  writeFileSync(join(o.out, 'bodies.json'), JSON.stringify(st.bodies || {}));
  if (!process.env.EV_DROP) {
    for (const id of st.custom_ids) {
      writeFileSync(join(o.out, `${id}.json`), JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: '{}', usage: {}, total_cost_usd: 0.001 }));
    }
  }
  st.cost_usd = 0.001;
  writeFileSync(sp, JSON.stringify(st));
}
JS

cat > "$work/bin/graphify" <<EOF
#!/usr/bin/env bash
[ "\$1" = extract ] || exit 0
# launch-profile-ok: claude here is the proof's own stand-in in its scratch folder
printf '%b' "\${EV_PROMPT:-extract a.md}" | claude -p --output-format json --no-session-persistence --model sonnet --json-schema '{}' >/dev/null 2>&1 || rc=\$?
python3 - "\$2" "\${rc:-0}" <<'PY'
import json, os, sys
root, rc = sys.argv[1], int(sys.argv[2])
nodes = []
if rc == 0:
    nodes.append({"id": "sem_a", "label": "alpha", "file_type": "concept", "_origin": "semantic", "source_file": os.path.join(root, "a.md")})
os.makedirs(os.path.join(root, "graphify-out"), exist_ok=True)
json.dump({"directed": False, "multigraph": False, "graph": {}, "nodes": nodes, "links": [], "hyperedges": []}, open(os.path.join(root, "graphify-out", "graph.json"), "w"))
PY
exit "\${rc:-0}"
EOF
chmod +x "$work/bin/graphify"

new_corpus() {
  mkdir -p "$1/graphify-out/cache/semantic"
  printf 'alpha\n' > "$1/a.md"
  printf '{"directed":false,"multigraph":false,"graph":{},"hyperedges":[],"nodes":[{"id":"code_a","label":"a.sh","file_type":"code","_origin":"ast","source_file":"a.sh"}],"links":[]}\n' > "$1/graphify-out/graph.json"
}

run_u() {
  EV_WS="$work" TMPDIR="$work/tmp" HIMMEL_API_LANE=on HIMMEL_API_ACCOUNT=A PATH="$work/bin:$PATH" \
    bash "$repo/scripts/graphify/semantic-update.sh" "$@" 2>&1
}

c1="$work/c1"; new_corpus "$c1"; : > "$work/batch.log"
run_u --name ev1 --corpus-root "$c1" --corpus-class himmel-code --backend claude-api >/dev/null || fail "submit 1 failed"
rc=0; out="$(EV_DROP=1 run_u --name ev1 --corpus-root "$c1" --corpus-class himmel-code --backend claude-api)" || rc=$?
[ "$rc" -eq 5 ] || fail "total replay miss expected exit 5, got $rc"
[ ! -e "$c1/graphify-out/semantic-batch" ] || fail "pending batch remained after total replay miss"
compgen -G "$c1/graphify-out/semantic-batch-retired-*" >/dev/null || fail "retired batch directory missing"
[ "$(grep -c '^submit ' "$work/batch.log")" -eq 1 ] || fail "total replay miss triggered a new submit"
[[ "$out" == *"missed every chunk"* ]] || fail "missing total-miss reason"
fcost="$(tail -1 "$c1/graphify-out/semantic-runs.jsonl" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("cost_usd",""))')"
[ "$fcost" = "0.001" ] || fail "expected retired failure row cost_usd=0.001, got '$fcost'"

bound='Now extract the knowledge graph from the following source file(s) and output ONLY the JSON object described above.'
body='<untrusted_source path="a.md">\nalpha\n</untrusted_source>'
c2="$work/c2"; new_corpus "$c2"
EV_PROMPT="OLD\n\n$bound\n\n$body" run_u --name ev2 --corpus-root "$c2" --corpus-class himmel-code --backend claude-api >/dev/null || fail "submit 2 failed"
EV_PROMPT="NEW\n\n$bound\n\n$body" run_u --name ev2 --corpus-root "$c2" --corpus-class himmel-code --backend claude-api >/dev/null || fail "body replay failed"
bm="$(tail -1 "$c2/graphify-out/semantic-runs.jsonl" | python3 -c 'import json,sys;print(json.load(sys.stdin).get("replay_body_matches",""))')"
[ "$bm" = "1" ] || fail "expected replay_body_matches=1, got '$bm'"
echo "EVIDENCE-CLAIM holds"

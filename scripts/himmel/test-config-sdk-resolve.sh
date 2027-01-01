#!/usr/bin/env bash
# Promise: Go and Node agree on guard modes, policy layers and limits.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
core="${1:-${HIMMEL_CORE_BIN:-}}"
registry="$root/scripts/guardrails/guards.json"
source "$root/scripts/lib/himmel-tmp.sh" || exit 1
sandbox="$(himmel_tmp_mkdir config-sdk)" || exit 1
trap 'rm -rf "$sandbox"' EXIT
build_core() {
  local out
  out="$(CGO_ENABLED=0 go -C "$1" build -trimpath -o "$2" ./cmd/himmel 2>&1)" && return 0
  printf '%s\n' "$out" >&2
  grep -Eq 'dial tcp|module lookup disabled by GOPROXY' <<<"$out" && return 3
  return 1
}
built=0
if [ -z "$core" ]; then
  export GOTOOLCHAIN=local; awk -v have="$(cd "$sandbox" && go env GOVERSION 2>/dev/null)" '$1 == "go" { sub(/^go/, "", have); split(have, h, "."); split($2, n, "."); for (i = 1; i <= 3; i++) if (h[i]+0 != n[i]+0) exit !(h[i]+0 > n[i]+0) }' "$root/core/go.mod" || { echo "SKIP: go is absent or older than core/go.mod (or set HIMMEL_CORE_BIN)"; exit 0; }
  core="$sandbox/himmel"
  build_core "$root/core" "$core" || {
    [ "$?" -eq 3 ] && { echo "SKIP: no Go modules here (not cached, and the module proxy cannot be reached)"; exit 0; }
    echo "FAIL: go build" >&2; exit 1
  }
  built=1
fi
[ -x "$core" ] || { echo "FAIL: no binary at $core" >&2; exit 2; }

driver="$sandbox/driver.mjs"
cat >"$driver" <<'JS'
const [policy, registry, legacyArg] = process.argv.slice(2);
const { explain, guardMode } = await import(policy);
const { readFileSync } = await import('node:fs');
const reg = JSON.parse(readFileSync(registry, 'utf8'));
const keys = [...new Set([...reg.guards.map(g => g.id), ...reg.guards.filter(g => g.legacyKey).map(g => g.legacyKey), 'no-such-guard'])];
const run = f => { try { return f(); } catch (e) { return { error: true }; } };
for (const k of keys) console.log(JSON.stringify({ kind: 'guard', key: k, got: run(() => explain('guard', k)) }));
for (const k of reg.guards.filter(g => g.legacyKey).map(g => g.legacyKey)) {
  console.log(JSON.stringify({ kind: 'legacy', key: k, got: run(() => guardMode(k, legacyArg === '1')) }));
}
for (const k of [...Object.keys(reg.limits), 'no-such-limit']) console.log(JSON.stringify({ kind: 'limit', key: k, got: run(() => explain('limit', k)) }));
JS

pass=0
fail=0
check_variant() {
  local name="$1" config="$2" conf="$3" witness="${4:-}"
  local home="$sandbox/$name/home" repo="$sandbox/$name/repo"
  mkdir -p "$home/.himmel" "$repo/.himmel"
  git init -q "$repo"
  if [ -n "$config" ]; then printf '%s' "$config" >"$home/.himmel/config.json"; fi
  if [ -n "$conf" ]; then printf '%s' "$conf" >"$repo/.himmel/project.conf"; fi
  local expected="$sandbox/$name/node.jsonl" actual="$sandbox/$name/core.jsonl"
  (cd "$repo" && HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$home" node "$driver" "$root/scripts/lib/policy.mjs" "$registry" 1) >"$expected" 2>"$sandbox/$name/node.err" || {
    echo "FAIL $name: the node driver failed"; cat "$sandbox/$name/node.err"; fail=$((fail + 1)); return
  }
  if grep -q 'refused' "$sandbox/$name/node.err"; then
    echo "FAIL $name: policy-home refused the HOME seam, so policy.mjs did not read the fixture"; fail=$((fail + 1)); return
  fi
  if [ -n "$witness" ] && ! grep -qF "$witness" "$expected"; then
    echo "FAIL $name: policy.mjs never answered $witness, so the fixture was not read"; fail=$((fail + 1)); return
  fi
  local args=(config resolve --project "$repo" --registry "$registry" --config "$home/.himmel/config.json")
  : >"$actual"
  while IFS= read -r row; do
    local kind key got
    kind="$(jq -r .kind <<<"$row")"
    key="$(jq -r .key <<<"$row")"
    case "$kind" in
      guard) got="$("$core" "${args[@]}" --json --guard "$key" 2>/dev/null)" || got='{"error":true}' ;;
      legacy) got="$("$core" "${args[@]}" --legacy --guard "$key" 2>/dev/null | jq -R .)" || got='{"error":true}' ;;
      limit) got="$("$core" "${args[@]}" --json --limit "$key" 2>/dev/null)" || got='{"error":true}' ;;
    esac
    jq -c --argjson got "$got" '.got = $got' <<<"$row" >>"$actual"
  done <"$expected"
  local rows diffs
  rows="$(wc -l <"$expected")"
  if diffs="$(diff <(jq -cS . "$expected") <(jq -cS . "$actual"))"; then
    echo "PASS $name: $rows rows identical"
    pass=$((pass + 1))
  else
    echo "FAIL $name:"
    printf '%s\n' "$diffs"
    fail=$((fail + 1))
  fi
}

check_build() {
  local name="$1" want="$2" mod="$sandbox/$1" rc
  mkdir -p "$mod/cmd/himmel"
  { echo 'module probe'; grep '^go ' "$root/core/go.mod"; echo "${4:-}"; } >"$mod/go.mod"
  printf 'package main\n%s\n' "$3" >"$mod/cmd/himmel/main.go"
  GOPROXY=off GOSUMDB=off GOFLAGS=-mod=mod GOMODCACHE="$mod/modcache" build_core "$mod" "$mod/out" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq "$want" ]; then
    echo "PASS $name: build_core returned $rc"
    pass=$((pass + 1))
  else
    echo "FAIL $name: build_core returned $rc, expected $want"
    fail=$((fail + 1))
  fi
}
if [ "$built" -eq 1 ]; then
  check_build broken-build 1 'func main( {'
  check_build no-modules 3 $'import _ "example.invalid/m"\nfunc main() {}' 'require example.invalid/m v1.0.0'
fi

check_variant empty '' ''
check_variant lowered '{"policy":{"guards":{"guard-worker-wakeup":"off","block-rogue-claude-schedule":"warn","block-read-secrets":"off","afk-denied-to-request":"warn"},"limits":{"fleetCap":7,"worktreeCeiling":0,"usageCapThreshold":101,"subagentCaps":{"spawnDepth":3}}}}' '' '"layer":"config.json:policy.guards"'
check_variant invalid-values '{"policy":{"guards":{"guard-worker-wakeup":"loud","block-rogue-claude-schedule":1},"workflowGuards":{"rogue_claude_schedule":true,"antigravity_orchestration":false},"limits":{"fleetCap":"5","apiMaxConcurrent":2.5}}}' ''
check_variant project-raises '{"policy":{"guards":{"guard-worker-wakeup":"off"}}}' $'policy.guards.guard-worker-wakeup = warn # raise\npolicy.guards.block-rogue-claude-schedule="enforce"\npolicy.guards.block-read-secrets=off\npolicy.limits.fleetCap=2\npolicy.limits.worktreeCeiling=500\npolicy.limits.usageCapThreshold=0050\n' '"layer":"project.conf"'
check_variant project-lowers '{"policy":{"guards":{"guard-worker-wakeup":"warn"}}}' $'policy.guards.guard-worker-wakeup=off\npolicy.limits.fleetCap=99\npolicy.limits.apiMaxConcurrent=-3\n'
check_variant null-policy '{"policy":null,"features":{}}' ''
check_variant bad-policy '{"policy":3}' ''
check_variant bad-json '{"policy":' ''

echo "test-config-sdk-resolve: $pass passed, $fail failed"
[ "$fail" -eq 0 ]

